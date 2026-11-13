version = "0.1.0"
author = "Nim defect investigation"
description = "Nested relative requirement reproducer"
license = "MIT"
bin = @["nested_app"]
binDir = ".build"
requires "nim >= 2.0.0"
requires "file://../nested/dep"
