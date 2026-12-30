{-# LANGUAGE OverloadedStrings #-}
module Main (main) where

import Data.Aeson (Value(..), eitherDecodeFileStrict', encodeFile)
import qualified Data.Aeson.KeyMap as K
import qualified Data.Map.Strict as M
import Data.List (isInfixOf)
import qualified Data.Text as T
import ProjectPlan (projectPackages, verifyPlan)
import System.Directory (createDirectory, createDirectoryLink)
import System.Environment (getEnv)
import System.FilePath ((</>))
import System.IO.Error (ioeGetErrorString)
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

main :: IO ()
main = do
  root <- getEnv "HEKATE_JOINT_ROOT"
  plan <- getEnv "HEKATE_JOINT_PLAN" >>= eitherDecodeFileStrict' >>= either fail pure
  names <- projectPackages "joint"
  let expected = M.fromList [(n, root </> n) | n <- names]
      fixtureAt projectRoot change = withSystemTempDirectory "plans" $ \temp -> do
        let path = temp </> "plan.json"
        case plan of
          Object top | Just (Array rows) <- K.lookup "install-plan" top ->
            encodeFile path (Object (K.insert "install-plan" (Array (fmap change rows)) top))
          _ -> fail "expected a real joint install-plan"
        verifyPlan projectRoot names path
      fixture = fixtureAt root
      update name field value row@(Object u)
        | K.lookup "pkg-name" u == Just (String name) = Object (K.insert field value u)
        | otherwise = row
      update _ _ _ row = row
      checkout path = Object (K.fromList [("type",String "local"),("path",String path)])
      setClient path = update "hekate-client" "pkg-src" (checkout path)
      relative row = foldr (\n -> update (T.pack n) "pkg-src" (checkout (T.pack ("./" ++ n)))) row names
      refuses reason err = reason `isInfixOf` ioeGetErrorString err
  hspec $ describe "Hekate joint plan" $ do
    it "accepts the real installed roots and their relative spellings" $ do
      fixture id `shouldReturn` expected
      fixture relative `shouldReturn` expected
    it "distinguishes an inplace Hackage unit from an extra local unit" $ do
      fixture (update "aeson" "style" (String "inplace")) `shouldReturn` expected
      fixture (update "aeson" "style" (String "local")) `shouldThrow` refuses "unexpected project packages"
    it "rejects a missing checkout and a different existing checkout" $ do
      fixture (setClient "./missing") `shouldThrow` refuses "checkout directory"
      fixture (setClient "./hekate-shared") `shouldThrow` refuses "canonical path"
    it "rejects an expected checkout directory redirected outside the project" $
      withSystemTempDirectory "extraction" $ \temp -> do
        let joint = temp </> "joint"
            outside = temp </> "relocated-client"
        createDirectory joint
        createDirectory outside
        createDirectory (joint </> "hekate-shared")
        createDirectory (joint </> "hekate-server")
        createDirectoryLink outside (joint </> "hekate-client")
        fixtureAt joint relative `shouldThrow` refuses "redirected checkout: hekate-client"
