# Baldr

Convenience tool for building and running C++ code.

Example commands:

```sh
baldr build
baldr run -t <target>
```

The CI pipeline is `ci/pipeline.sh`, run with [Ystre CI](https://ystre.github.io/yci)
(`deps/yci`): `--list` shows the stages, `--only <stage>` runs one. For a clean,
end-to-end verification, use `ci/pipeline.sh --clean`: it runs every stage on a
fresh clone of `HEAD` in `/tmp/workspace/baldr`. The installer, the debug info and
the coverage report end up in `build/ci/latest/artifacts` of this repository.

See `doc` directory for detailed documentation.

## Project Structure

```
├── baldr                   # Baldr CLI tool
├── cmake                   # Internal CMake modules
├── ci                      # CI pipeline (Ystre CI)
├── doc
├── libutl                  # Utility library (will be moved out for reuse)
├── tests                   # Functional tests
└── tools
```
