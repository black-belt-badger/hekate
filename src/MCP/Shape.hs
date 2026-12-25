-- Wire names are explicit. Generic selector derivation is optional.
module MCP.Shape
  ( Record, noArguments, textField, numberField, combine, convert, record
  , Portable, portable, integer, schema, pack, unpackAt, Width(..)
  ) where
import MCP.Contract
