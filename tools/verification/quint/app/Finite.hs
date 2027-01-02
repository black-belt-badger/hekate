{-# LANGUAGE OverloadedStrings #-}

module Finite (Graph, Obligations (..), explore, report, replay) where

import Control.Monad (foldM, unless)
import Data.Aeson (ToJSON (..), Value, object, (.=))
import Data.Aeson.Types (Pair)
import qualified Data.Aeson as JSON
import qualified Data.Graph as SCC
import qualified Data.IntMap.Strict as IntMap
import Data.IntMap.Strict (IntMap)
import qualified Data.IntSet as IntSet
import qualified Data.Map.Strict as Map
import qualified Data.Sequence as Seq
import Data.Sequence (ViewL (..), (|>))
import qualified Data.Set as Set
import Data.Text (Text)
import QuintIR (Model)
import qualified QuintIR as IR

data Row = Row
  { state :: IR.Value
  , successors :: [(Text, Int)]
  , predecessor :: Maybe (Text, Int)
  }

data Graph = Graph
  { rows :: IntMap Row
  , initialCount :: Int
  }

explore :: Model -> Either String Graph
explore model = do
  initials <- Set.toAscList <$> (IR.execute model "Initial" [] >>= IR.asSet)
  unless (not (null initials)) $ Left "empty initial set"
  let count = length initials
      starting = zip [0 ..] initials
      found = Map.fromList [(s, i) | (i, s) <- starting]
      pending = Seq.fromList [(i, s, Nothing) | (i, s) <- starting]
  Graph <$> visit found pending IntMap.empty <*> pure count
  where
    visit found pending done = case Seq.viewl pending of
      EmptyL -> Right done
      (index, current, parent) :< remaining -> do
        edges <- Set.toAscList <$> (IR.execute model "Next" [current] >>= IR.asEdges)
        let (seen, queued, reversed) = foldl' (discover index) (found, remaining, []) edges
            row = Row current (reverse reversed) parent
        visit seen queued (IntMap.insert index row done)
    discover index (found, pending, edges) (label, target) =
      case Map.lookup target found of
        Just j -> (found, pending, (label, j) : edges)
        Nothing ->
          let j = Map.size found
          in (Map.insert target j found, pending |> (j, target, Just (label, index)), (label, j) : edges)

data Step = Step Text Value
  deriving (Eq, Show)

instance ToJSON Step where
  toJSON (Step action observed) = object ["action" .= action, "state" .= observed]

instance JSON.FromJSON Step where
  parseJSON = JSON.withObject "trace step" $ \obj -> Step <$> obj JSON..: "action" <*> obj JSON..: "state"

traceTo :: [Text] -> Graph -> Int -> [Step]
traceTo hidden graph end = walk end []
  where
    walk i tailSteps =
      let row = rows graph IntMap.! i
      in case predecessor row of
        Nothing -> Step "Init" (project hidden (state row)) : tailSteps
        Just (label, parent) -> walk parent (Step label (project hidden (state row)) : tailSteps)

project :: [Text] -> IR.Value -> Value
project hidden (IR.Record fields) = toJSON (foldr Map.delete fields hidden)
project _ value = toJSON value

data Obligations = Obligations
  { invariants :: [Text]
  , actions :: [Text]
  , temporal :: [Text]
  , unfairControl :: Bool
  , hiddenFields :: [Text]
  }

data Check = Invariant Int Text | Action Text

checkName :: Check -> Text
checkName (Invariant _ name) = name
checkName (Action name) = name

holds :: Model -> Check -> IR.Value -> Either IR.Value (Set.Set IR.Value) -> Either String Bool
holds model (Invariant n name) current (Right targets) =
  IR.execute model name (current : [IR.Set targets | n == 2]) >>= IR.asBool
holds model (Action name) current (Left target) =
  IR.execute model name [current, target] >>= IR.asBool
holds _ _ _ _ = Left "invalid property input"

invariant :: Model -> Text -> Either String Check
invariant model name = do
  n <- IR.arity model name
  unless (n == 1 || n == 2) $ Left ("invalid invariant arity: " ++ show name)
  pure (Invariant n name)

testGraph :: Model -> [Text] -> Graph -> Check -> Either String Value
testGraph model hidden graph check = do
  (total, failure) <- foldM test (0 :: Int, Nothing) (IntMap.toAscList (rows graph))
  unless (total > 0) $ Left ("unobserved property " ++ show (checkName check))
  pure $ object $ case failure of
    Nothing -> ["result" .= ("holds" :: Text), "tested" .= total]
    Just witness -> ["result" .= ("violated" :: Text), "tested" .= total, "trace" .= witness]
  where
    rowState i = state (rows graph IntMap.! i)
    test tally (i, row) = case check of
      Invariant _ _ -> do
        let targets = Set.fromList [rowState j | (_, j) <- successors row]
        visit tally (state row) (Right targets) (traceTo hidden graph i)
      Action _ ->
        foldM (\acc (label, j) -> visit acc (state row) (Left (rowState j))
          (traceTo hidden graph i ++ [Step label (project hidden (rowState j))])) tally
          [(label, j) | (label, j) <- successors row, j /= i]
    visit (count, witness) current context trace = do
      ok <- holds model check current context
      let failure = if ok then witness else Just (maybe trace id witness)
      pure (count + 1, failure)

report :: Model -> Graph -> Obligations -> Either String Value
report model graph obligations = do
  inv <- traverse (invariant model) (invariants obligations)
  let checks = inv ++ map Action (actions obligations)
      indexed = IntMap.toAscList (rows graph)
      outgoing = map (successors . snd) indexed
      nonstuttering = [label | (i, row) <- indexed, (label, j) <- successors row, i /= j]
      counts = Map.fromListWith (+) [(label, 1 :: Int) | label <- nonstuttering]
  outcomes <- traverse (testGraph model (hiddenFields obligations) graph) checks
  (progressChecks, fairStats) <- temporalReport model graph obligations
  pure $ object
    [ "states" .= map (state . snd) indexed
    , "initial" .= IntSet.fromDistinctAscList [0 .. initialCount graph - 1]
    , "edges" .= outgoing
    , "checks" .= Map.fromList (zip (map checkName checks) outcomes ++ progressChecks)
    , "exploration" .= object
        ([ "initial" .= initialCount graph
         , "states" .= length indexed
         , "edges" .= sum (map length outgoing)
         , "nonstuttering" .= length nonstuttering
         , "quiescent" .= length (filter null outgoing)
         , "pending" .= (0 :: Int)
         , "actionOccurrences" .= counts
         ] ++ fairStats)
    ]

temporalReport :: Model -> Graph -> Obligations -> Either String ([(Text, Value)], [Pair])
temporalReport model graph obligations
  | null (temporal obligations) && not (unfairControl obligations) = pure ([], [])
  | otherwise = do
      relation <- IR.fairRelation model
      clauses <- IR.progressClauses model relation
      unless (clauses == temporal obligations) $ Left "progress clauses differ from the request"
      advances <- IntMap.traverseWithKey (fairTargets model graph relation) (rows graph)
      checks <- traverse (progress graph model advances) clauses
      control <- case (unfairControl obligations, checks) of
        (False, _) -> pure []
        (True, ("Claimed", verdict, truth, first, _) : _) -> do
          unless (not (IntSet.null (advances IntMap.! first))) $ Left "unfair stuttering witness is disabled"
          pure ["withoutFairness" .= object (verdict "violated" ++
            [ "clause" .= ("Claimed" :: Text)
            , "prefix" .= traceTo (hiddenFields obligations) graph first
            , "cycle" .= ["Stutter" :: Text]
            , "enabled" .= True
            , "occurs" .= False
            , "predicateTruth" .= IntMap.elems truth
            ])]
        _ -> Left "missing Claimed fairness control"
      pure
        ( [(name, object (verdict result ++ ["predicateTruth" .= IntMap.elems truth]))
          | (name, verdict, truth, _, result) <- checks
          ]
        , [ "fairness" .= relation
          , "enabled" .= length (filter (not . IntSet.null) (IntMap.elems advances))
          , "occurrences" .= sum (map IntSet.size (IntMap.elems advances))
          , "advanceTargets" .= IntMap.elems advances
          ] ++ control
        )

fairTargets :: Model -> Graph -> Text -> Int -> Row -> Either String IntSet.IntSet
fairTargets model graph relation source row = do
  actual <- IR.execute model relation [state row] >>= IR.asEdges
  let outgoing = [(label, j, state (rows graph IntMap.! j)) | (label, j) <- successors row]
      offered = Set.fromList [(label, target) | (label, _, target) <- outgoing]
  unless (actual `Set.isSubsetOf` offered) $ Left "fair action contains a transition outside Next"
  pure (IntSet.fromList [j | (label, j, target) <- outgoing, j /= source, Set.member (label, target) actual])

data Suffix = Suffix
  { triggers :: IntSet.IntSet
  , reachable :: IntSet.IntSet
  , disabled :: Int
  , internal :: Int
  }

-- A response-free suffix can stutter forever if the whole action is
-- disabled. Otherwise a fair infinite suffix must traverse an action edge
-- within a strongly connected component of the response-free graph.
suffix :: Graph -> IntMap IntSet.IntSet -> IntMap (Bool, Bool) -> Suffix
suffix graph advances truth =
  let starts = IntMap.keysSet (IntMap.filter (== (True, False)) truth)
      reached = visit starts (Seq.fromList (IntSet.toAscList starts))
      outgoing i = [j | (_, j) <- successors (rows graph IntMap.! i)]
      visit seen queue = case Seq.viewl queue of
        EmptyL -> seen
        i :< rest ->
          let fresh = IntSet.fromList [j | j <- outgoing i, not (snd (truth IntMap.! j)), IntSet.notMember j seen]
          in visit (IntSet.union seen fresh) (rest <> Seq.fromList (IntSet.toAscList fresh))
      components = SCC.stronglyConnComp [(i, i, outgoing i) | i <- IntSet.toList reached]
      within component =
        let members = IntSet.fromList (SCC.flattenSCC component)
        in sum [IntSet.size (IntSet.intersection members (advances IntMap.! i)) | i <- IntSet.toList members]
  in Suffix starts reached
       (length [i | i <- IntSet.toList reached, IntSet.null (advances IntMap.! i)])
       (sum (map within components))

progress :: Graph -> Model -> IntMap IntSet.IntSet -> Text
         -> Either String (Text, Text -> [Pair], IntMap (Bool, Bool), Int, Text)
progress graph model advances name = do
  truth <- traverse (IR.monitor model name . state) (rows graph)
  let bad = suffix graph advances truth
      n = IntMap.size truth
      verdict result =
        [ "result" .= result
        , "tested" .= n
        , "triggers" .= IntSet.size (triggers bad)
        , "suffix" .= IntSet.size (reachable bad)
        , "disabled" .= disabled bad
        , "internalAdvance" .= internal bad
        , "predicateStates" .= n
        , "antecedents" .= length (filter fst (IntMap.elems truth))
        , "responses" .= length (filter snd (IntMap.elems truth))
        ]
  case IntSet.minView (triggers bad) of
    Nothing -> Left ("unobserved progress clause " ++ show name)
    Just (first, _) ->
      let result = if disabled bad > 0 || internal bad > 0 then "violated" else "holds"
      in pure (name, verdict, truth, first, result)

-- Resolve each step against the original operators. Compare the full value
-- and the transition label before checking the violated property.
replay :: Model -> [Text] -> Text -> Text -> Text -> [Step] -> Either String ()
replay model hidden caseId kind property path = case path of
  Step "Init" observed : rest -> do
    initials <- IR.execute model "Initial" [] >>= IR.asSet
    first <- unique "initial state" [s | s <- Set.toList initials, project hidden s == observed]
    (before, lastState) <- foldM advance (Nothing, first) rest
    valid <- case (kind, before) of
      ("invariant", _) -> do
        check <- invariant model property
        targets <- IR.execute model "Next" [lastState] >>= IR.asEdges
        holds model check lastState (Right (Set.map snd targets))
      ("action", Just (_, previous)) | previous /= lastState ->
        holds model (Action property) previous (Left lastState)
      ("unfair", _) -> do
        relation <- IR.fairRelation model
        outcomes <- IR.execute model relation [lastState] >>= IR.asEdges
        truth <- IR.monitor model property lastState
        unless (truth == (True, False) && any ((/= lastState) . snd) outcomes) $
          Left "expected trigger, no response, and an enabled fair action at stutter"
        pure False
      _ -> Left "expected a nonstuttering terminal property step"
    unless (not valid) $ Left "terminal step does not violate the claimed property"
    if caseId == "intake/lost" && property == "NoLateCancel"
      then julyCancellation before lastState
      else pure ()
  _ -> Left "expected Init at step 0"
  where
    advance (_, previous) (Step action observed) = do
      candidates <- IR.execute model "Next" [previous] >>= IR.asEdges
      target <- unique ("successor " ++ show action)
        [s | (label, s) <- Set.toList candidates, label == action, project hidden s == observed]
      pure (Just (action, previous), target)
    unique _ [value] = Right value
    unique label _ = Left ("illegal or ambiguous " ++ label)

julyCancellation :: Maybe (Text, IR.Value) -> IR.Value -> Either String ()
julyCancellation before after = case (before, after) of
  (Just ("Cancel", IR.Record s), IR.Record t)
    | matches s [("date", IR.Str "jul"), ("job", IR.Str "running"), ("notice", IR.Str "-"), ("effect", IR.Bool True)]
    , matches t [("date", IR.Str "jul"), ("job", IR.Str "suppressed"), ("notice", IR.Str "opaqueToken"), ("effect", IR.Bool True)] ->
      Right ()
  _ -> Left "expected July opaque cancellation after effect and before commitment"
  where
    matches fields = all (\(key, value) -> Map.lookup key fields == Just value)
