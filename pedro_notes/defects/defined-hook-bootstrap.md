# Bootstrap compilers without DefinedHook

At `fbaf695f03119571a1df0ccb0d4d73fbd5298c99`, `mise run build` failed while loading `system` for the build script.
The previous bootstrap compiler warned about unknown magic `DefinedHook`, then required an implementation for `system.definedHook`.
No compiler build could start.

`lib/system/compilation.nim` declared the magic even when the compiler did not implement it.
The compiler now advertises `nimHasDefinedHook` alongside its other feature symbols.
Only a compiler with this capability sees the declaration, so an older compiler can build the first stage without providing a substitute predicate.

The [regression](../../tests/compiler/tdefinedhookbootstrap.nim) checks availability with the symbol present and with `-u:nimHasDefinedHook`.
The old `bin/nim check --skipUserCfg --skipParentCfg --hints:off tests/compiler/tdefinedhookbootstrap.nim` passed.
`mise run build` built both release stages and passed the smoke test and both feature configurations.
The rebuilt compiler passed [the hook behavior tests](../../tests/concepts/tdefined_hook.nim) on C and JavaScript using Node 24.
The old compiler can load the library but cannot use the new feature.
