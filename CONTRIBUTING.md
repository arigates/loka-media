# Contributing to Loka Media

Thanks for wanting to help. All changes reach `main` through a pull request; direct pushes to `main` are blocked.

## How to contribute

1. **Fork** the repository and clone your fork.
2. **Create a branch** for your change:
   ```bash
   git checkout -b fix/short-description
   ```
3. **Make the change.** Keep a pull request to one topic; smaller ones are reviewed faster.
4. **Check that it builds and the engine tests pass:**
   ```bash
   brew install webp
   ./build.sh
   swift run -c release SelfTest /tmp
   ```
5. **Push** the branch to your fork and **open a pull request** against `main`.

A maintainer reviews every pull request. It needs one approval, and all review conversations resolved, before it can be merged.

## Reporting bugs and suggesting features

Open an issue. For a bug, include your macOS version, what you did, what you expected and what happened instead. A sample file that reproduces the problem helps a lot.

## Code notes

- `Sources/MediaCore` is the processing engine and has no UI code. `Sources/MediaProcessor` is the SwiftUI app.
- The project builds with the Command Line Tools alone; please do not add anything that requires the full Xcode app to build.
- Originals are never modified: every tool writes a new file.

## Licence

By contributing you agree that your contribution is licensed under the project's [MIT License](LICENSE).
