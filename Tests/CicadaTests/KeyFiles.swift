import Testing

/// Suites that use the key files (`AIKey.folderOverride` is one per process, and so is the stub
/// server): one at a time, or one suite's folder swaps under another's test.
@Suite(.serialized) struct KeyFiles {}
