# larakube-runner

The disposable job image LaraKube Cloud runs for each server operation. It runs one allow-listed LaraKube CLI command, keeps credentials out of pod logs, and posts a signed result.

Production must pin an image digest (`main` builds `stable`). Local and staging follow `canary` (`develop` builds `canary`).

```
ghcr.io/luchavez-technologies/larakube-runner:canary
```

## Jobs that run in another image

Making a new app needs the framework's installer, which lives in a builder image
(`larakube-builder`), not here. That job starts this image first to run `larakube-runner-export <folder>`,
which copies the LaraKube CLI and the entrypoint into a shared volume, then runs the entrypoint from
that volume inside the builder image. The entrypoint uses the LaraKube CLI that sits beside it, so
the allow-list, the hidden output and the signed result are the same in both places.

## License

The files in this repository are source-available under [`FSL-1.1-MIT`](LICENSE). The image also contains the LaraKube CLI, Debian, OpenTofu, kubectl and other third-party software, which keep their own licenses.

Contributions require the [Contributor License Agreement](CLA.md).
