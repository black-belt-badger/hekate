{-# LANGUAGE OverloadedStrings #-}
module ShapeSpec (spec) where

import Data.Aeson (object, (.=))
import Data.Either (isLeft)
import Data.Text (Text, pack)
import GHC.Generics (Generic)
import Hekate.Shape hiding (pack)
import qualified Hekate.Shape as Shape
import Test.Hspec
import Test.QuickCheck

data Ticket = Ticket { title :: Text, revision :: Portable }
  deriving (Eq, Show, Generic)

limit :: Integer
limit = 9007199254740991

spec :: Spec
spec = do
  describe "portable integers" $ do
    it "accepts both endpoints without rounding" $
      map (fmap integer . portable) [-limit, limit] `shouldBe` [Right (-limit), Right limit]
    it "preserves generated in-range values" $
      property $ forAll (chooseInteger (-limit, limit)) $ \n ->
        fmap integer (portable n) === Right n
    it "rejects both immediate neighbours" $
      property $ conjoin
        [ counterexample ("input = " ++ show n) $
            conjoin [property (isLeft (portable n)),
                     property (isLeft (unpackAt Closed (numberField "n") (object ["n" .= n])))]
        | n <- [limit + 1, -limit - 1] ]
  describe "public record codecs" $ do
    it "round trips generated named products through both widths" $
      property $ forAll (chooseInteger (-limit, limit)) $ \n -> \s ->
        case (record ["title", "revision"], portable n) of
          (Right shape, Right value) ->
            let ticket = Ticket (pack s) value
                wire = Shape.pack shape ticket
            in conjoin [wire === object ["title" .= title ticket, "revision" .= integer (revision ticket)],
                        unpackAt Closed shape wire === Right ticket,
                        unpackAt Project shape wire === Right ticket]
          _ -> counterexample "supported record rejected" False
    it "rejects unknown fields only in closed records" $ do
      let extra = object ["extra" .= True]
      unpackAt Closed noArguments extra `shouldBe` Left (["extra"], "unexpected property")
      unpackAt Project noArguments extra `shouldBe` Right ()
