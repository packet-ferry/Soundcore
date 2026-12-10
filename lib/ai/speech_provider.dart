enum SttProvider {
  apple('Apple 设备端'),
  soniox('Soniox'),
  gemini('Gemini (Live + 4)'),
  qwen('Qwen3.8-Omni-Flash'),
  moss('MOSS Pro'),
  xfyun('讯飞'),
  volc('火山引擎');

  const SttProvider(this.label);
  final String label;

  /// Providers that only transcribe saved files after recording ends.
  bool get fileOnly => this == moss || this == xfyun || this == volc;

  static SttProvider? parse(Object? value) {
    for (final provider in values) {
      if (provider.name == value) return provider;
    }
    return null;
  }
}

SttProvider initialSpeechProvider({
  required SttProvider? saved,
  required bool appleSupported,
  required bool sonioxConfigured,
  bool geminiConfigured = false,
}) =>
    saved ??
    (geminiConfigured
        ? SttProvider.gemini
        : sonioxConfigured
        ? SttProvider.soniox
        : appleSupported
        ? SttProvider.apple
        : SttProvider.gemini);
