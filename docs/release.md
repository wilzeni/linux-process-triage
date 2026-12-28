# Release engineering

Linux Process Triage is distributed as a standalone Bash executable named `process-triage`, accompanied by a `SHA256SUMS` file. There is no compiled binary, mandatory container image or bundled runtime. The MIT license notice is included in the executable itself.

## Maintainer workflow

1. Update the tool version, changelog, sample reports and version-specific tests.
2. Run the standard and privileged suites on an authorized Linux test system. Commit the changes and wait for the compatibility CI matrix to pass on the exact release commit.
3. Create an annotated tag on that validated commit. Do not retarget a published release tag.
4. Build and validate the release artifacts locally.
5. Push the tag, create the GitHub Release and attach both artifacts from the validated build directory. Review the release before publishing.

## Build from an annotated tag

The build helper requires Git, Bash and GNU-compatible core utilities. It extracts the executable byte-for-byte from the specified local annotated tag, validates Bash syntax and the executable version, and writes a SHA-256 checksum. It refuses to overwrite an existing release directory.

For example, after the validated version commit is tagged:

```bash
bash scripts/build-release.sh v0.1.0
```

Output:

```text
dist/v0.1.0/
    process-triage
    SHA256SUMS
```

The `dist/` directory is intentionally ignored by Git. The build does not create or push tags, upload assets or publish a release.

## Verify the artifacts

```bash
cd dist/v0.1.0
sha256sum --check SHA256SUMS &&
./process-triage --version &&
./process-triage --help &&
./process-triage --pid "$$" &&
./process-triage --pid "$$" --format json
```

Test the executable from a directory outside the source checkout to confirm it has no checkout-relative runtime dependencies. Verify the standalone executable matches the blob at the release tag and ensure the MIT notice is present.

After publication, download the two assets from the release page and verify them again. Checksums detect mismatched or corrupted files; they are not a substitute for authenticating the source of downloaded code.

Do not publish a release if the exact tagged commit has failed CI or if artifact validation fails. If a published release needs a fix, create a new version and tag.
