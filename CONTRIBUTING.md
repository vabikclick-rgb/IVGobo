# Contributing to IVGobo

## Send a pull request

Fork the repository, create a focused branch and open a pull request against `main`. Include the problem, the proposed change and the results of your checks. The maintainer reviews changes before merging and may ask for revisions.

## Contribution terms

Submit only material you have the right to share under the [IVGobo Community License 1.0](LICENSE). Identify third-party material and its terms separately. Contributors retain copyright in their own contributions. A pull request does not transfer ownership or grant separate commercial relicensing rights. Any additional permissions require a separate agreement.

## Reproduce an issue

Please include your Mac chip, macOS version, IVGobo version and the route you used. Say whether a project was already open. For a render problem, include the dimensions, frame rate, frame range and format. A small synthetic scene helps us reproduce the issue. Keep your project and chat logs private.

## Change the implementation

The Rust entry point lives in `src/`. The native renderer and stdio tools are in `mac/`. The window and built-in assistant are in `viewer/`. Both use `shared/`. The client in `python/` speaks to the same MCP process.

Build locally with `./build.sh`. Use a separate folder with synthetic inputs. Check the relevant paths before and after your change. For a tool change, compare discovery and calls from an external client and Project tools. For an export change, reopen the project, check the output and try cancellation. Include what you tested and any limits of that check in your pull request.

For a module change, keep the exact package version, dependency requirements, hashes and notices together. See [package registry](GUIDE.md#package-registry) and [third-party notices](THIRD-PARTY.md). Check existing scenes offline as well as the new capability.

Use English for the product and its documentation. When adding a tool, let agents choose how to combine it with the libraries already in a scene.

## Privacy

Review your changes before posting. Omit machine-specific paths, copied MCP settings, keys, project data, generated media and signing material. See [security reporting](SECURITY.md) for sensitive issues.
