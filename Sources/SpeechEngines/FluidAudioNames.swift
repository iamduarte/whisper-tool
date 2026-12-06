#if canImport(FluidAudio)
import FluidAudio

// FluidAudio and WhisperCore both define `Language` and `DownloadProgress`,
// and FluidAudio also declares a `struct FluidAudio`, so `FluidAudio.Language`
// doesn't name the module's type. This file imports only FluidAudio, so the
// names below are unambiguous here.
typealias FluidLanguage = Language
typealias FluidDownloadProgress = DownloadProgress
#endif
