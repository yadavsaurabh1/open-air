# openair_engine

The network side of OpenAir: the split proxy, the DNS fix and WARP. Every platform runs the same engine. Desktop runs it as its own process, and Android runs it in a background isolate. The app controls it over a small HTTP API (`lib/src/api.dart`).

```sh
dart run bin/openair_engine.dart serve --data DIR --bin DIR [--port N] --token T [--no-system]
```

`--bin` is the folder that holds `ciadpi`, `xray` and `usque`; see `tools/fetch_helpers.sh`.
