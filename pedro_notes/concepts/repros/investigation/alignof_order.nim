type
  ByteAligned = array[3, byte]
  WordAligned = array[3, uint64]
  ByteAlignment = concept x
    alignof(x) == 1
static:
  when defined(wordFirst):
    echo "word first: ", WordAligned is ByteAlignment
    echo "byte second: ", ByteAligned is ByteAlignment
  else:
    echo "byte first: ", ByteAligned is ByteAlignment
    echo "word second: ", WordAligned is ByteAlignment
  echo "concrete: ", alignof(ByteAligned), " / ", alignof(WordAligned)
