# AGENTS.md

This project is a Mamba command-line application.

Scaffold new commands, classes, services, and components with the `mamba` CLI
generators (`mamba command`, `mamba class`, `mamba service`, `mamba component`,
`mamba test`, `mamba binary`). Generator recipes and rules:
`docs/agents/mamba-generators.md`; `mamba --help` has the full surface.

## Testing

Run the fast lane while iterating:

```text
dart test -x host-integration -x production-process
```

Plain `dart test` runs the full suite. Tests tagged `host-integration` require
real host filesystem or network semantics; tests tagged `production-process`
exercise the compiled CLI process contract and multiprocess coordination.
