version = "0.1.0"
author = "Nim defect investigation"
description = "Local requirement validation reproducer"
license = "MIT"
bin = @["note_app"]
binDir = ".build"
requires "nim >= 2.0.0"
requires "file://../dep"
