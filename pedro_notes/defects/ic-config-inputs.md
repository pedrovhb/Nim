# IC ignored changes to configuration lookup and dynamic project settings

## Symptom

At `c948a9c0e63c187420e06ab5d7c7502036ced909`, adding `nim.cfg` to a project after a successful `nim c --ic:on` build could leave the previous executable current.
The [regression](../../tests/compiler/ticconfiginputs.nim) expects `true false` after the new file defines `optionA`.
The unmodified compiler continued to print `false false`.
An environment-dependent `config.nims` could similarly reuse a previous value with no script edit.

## Cause and change

The driver validated only files that existed on the prior load, by comparing timestamps.
The producer now records positive and negative lookups in order, including a missing higher-priority `.nimcfg`.
A matching digest lets the driver reuse a static input.
User and project NimScript and interpolation-bearing configuration files can depend on ambient state, so the producer evaluates them once per invocation.
Workers continue to share that snapshot.
The effective switches still determine semantic cache identity.

## Validation and limits

The test creates, replaces and removes project configuration, restores an old mtime, changes precedence, and toggles an environment variable without touching the script.
`mise run build` produced byte-identical release stages and passed the smoke test.
Testament passed `ticconfiginputs`, `ticprojectconfig`, `tconfig_invalidation` and `tconfignimsdefine`.
This assumes the installed system configuration has the distribution's normal flag-driven behavior.
The driver checks changes to the installed files but does not model arbitrary external dependencies in a customized system script.
