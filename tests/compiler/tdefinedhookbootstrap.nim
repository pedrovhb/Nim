discard """
  matrix: "; -u:nimHasDefinedHook"
"""

# The bootstrap compiler does not advertise the magic. It must be able
# to load system without an unknown magic or an incomplete declaration.
static:
  doAssert declared(definedHook) == defined(nimHasDefinedHook)
