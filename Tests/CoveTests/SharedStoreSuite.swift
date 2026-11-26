import Testing

/// Shared serialized suite for GUI tests that swap process-wide singletons (`TagStore.shared`,
/// `PresetStore.shared`, or `StateStore.shared.state.language`) so parallel test runs never race.
@Suite(.serialized)
struct SharedStoreTests {}
