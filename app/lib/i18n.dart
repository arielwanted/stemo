// Español o inglés. Sin archivos de traducciones: cada frase lleva las dos versiones
// donde se usa, `tr('Cancelar', 'Cancel')`.
import 'dart:ui';

/// Idioma elegido en Ajustes (se guarda en ajustes.json).
enum AppLanguage { auto, es, en }

/// Idioma en uso. Es global de cada Isolate: quien lance uno que escriba textos debe pasarlo.
bool spanish = true;

bool resolveSpanish(AppLanguage l) => switch (l) {
  AppLanguage.es => true,
  AppLanguage.en => false,
  AppLanguage.auto => PlatformDispatcher.instance.locale.languageCode == 'es',
};

String tr(String es, String en) => spanish ? es : en;
