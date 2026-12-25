<!-- openwiki:v1 {"module":"console/client","sourcesHash":"7cb8463403bc901a6377a8ba6f4a1d973865df663b7ff8e7ad90585531b38e5d","sourceSha":"f3e2d90d04f09a99af8fdf72049e2b94d5e1da3e","sources":["console/client/build.mjs"]} -->
# console/client

> Written by a model from the files listed below. Whoever can change those files can influence this text: check a claim in the code before relying on it.

This module builds the bundle for the console client.

## Interface

`console/client/build.mjs` exports no names. It is a top-level module that imports `buildClient` and invokes it once as `await buildClient()` with no arguments. No caller of this file is shown in the provided source; it is executed directly rather than imported for its values.

## Contracts

The module passes no configuration to `buildClient`, so all bundling behaviour is determined by that imported function, whose implementation was not provided. It contains no argument validation, branching, or error handling of its own. Because the call is awaited at top level with no surrounding `try`/`catch`, a rejection from `buildClient` is not handled in this file.

## Connections

The module depends on the `buildClient` export from `@​hatch/space-sdk/build`. It has no other imports, reads no local files, and references no environment variables or arguments in the shown code.

## Review notes

When this file changes, check whether arguments, error handling, or additional imports have been introduced, since it currently delegates all work to `buildClient` unchanged. Any change to the `@​hatch/space-sdk/build` dependency or to the expected `buildClient` signature affects this module directly; the SDK implementation itself is outside the provided source and cannot be assessed here.

<!-- openwiki:generated -->

## Files

- `console/client/build.mjs`
