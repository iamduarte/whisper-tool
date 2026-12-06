import WhisperCore

/// Every speech engine this build can run. Whisper everywhere; Parakeet on
/// macOS, where FluidAudio (Core ML) is linked.
public enum Engines {
    public static func providers(whisperStore: ModelStore = ModelStore(), useGPU: Bool = true) -> ModelProviders {
        var providers: [ModelProvider] = [WhisperModelProvider(store: whisperStore, useGPU: useGPU)]
        #if canImport(FluidAudio)
        providers.append(ParakeetModelProvider())
        #endif
        return ModelProviders(providers)
    }
}
