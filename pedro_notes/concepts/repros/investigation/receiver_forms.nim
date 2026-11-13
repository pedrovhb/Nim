type Value = object
proc plain(x: Value) = discard
proc numeric(x: int) = discard
proc general[T](x: T) = discard
type
  ObjectCall = concept var x
    plain(x)
  IntCall = concept var x
    numeric(x)
  GenericCall = concept var x
    general(x)
static:
  echo "var object->value: ", Value is ObjectCall
  echo "var int->value: ", int is IntCall
  echo "var object->generic: ", Value is GenericCall
  echo "var int->generic: ", int is GenericCall
