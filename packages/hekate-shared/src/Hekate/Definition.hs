{-# LANGUAGE GADTs, RoleAnnotations #-}
module Hekate.Definition where
import Data.Text (Text)
import Hekate.Contract

type role Definition nominal nominal
data Definition i o where
  Product :: Tool i o -> Definition i o
  Display :: Text -> Text -> Record i -> Definition i [Text]

structured :: Text -> Text -> Record i -> Record o -> Either Text (Definition i o)
structured n d i o = Product <$> tool n d i o

display :: Text -> Text -> Record i -> Either Text (Definition i [Text])
display n d i = tool n d i noArguments >> pure (Display n d i)
