import 'i18n.dart';

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'engine/model_store.dart';
import 'main.dart';
import 'ui/palette.dart';

/// Descargar (con huella SHA-256), ver y quitar los modelos. Devuelve `true` si algo cambió.
class ModelsScreen extends StatefulWidget {
  const ModelsScreen({super.key, required this.info});
  final DeviceInfo info;

  @override
  State<ModelsScreen> createState() => _ModelsScreenState();
}

class _ModelsScreenState extends State<ModelsScreen> {
  late final ModelStore _store = ModelStore(
    widget.info.filesDir,
    const MethodChannel('open_stems/platform'),
  );

  /// Cola de descargas: se baja de una en una.
  final List<ModelSpec> _queue = [];
  ModelSpec? _active;
  ModelDownload? _handle;
  int _done = 0;
  bool _changed = false;
  final Map<String, String> _errors = {};

  static String _mb(int bytes) => '${(bytes / (1 << 20)).round()} MB';

  @override
  void dispose() {
    _queue.clear();
    _handle?.cancel(); // lo bajado se conserva para reanudar
    super.dispose();
  }

  void _enqueue(Iterable<ModelSpec> models) {
    for (final m in models) {
      if (_store.installed(m) || _queue.contains(m) || _active == m) continue;
      _errors.remove(m.file);
      _queue.add(m);
    }
    setState(() {});
    if (_active == null) unawaited(_next());
  }

  Future<void> _next() async {
    while (_queue.isNotEmpty && mounted) {
      final m = _queue.removeAt(0);
      final handle = ModelDownload();
      setState(() {
        _active = m;
        _handle = handle;
        _done = _store.partial(m);
      });
      try {
        final ok = await _store.download(m, handle, (done, _) {
          if (mounted && done - _done > (1 << 20) || done == m.bytes) {
            if (mounted) setState(() => _done = done);
          }
        });
        if (ok) {
          _changed = true;
        } else {
          _queue.clear(); // cancelar una descarga cancela las que esperan
        }
      } on ModelDownloadException catch (e) {
        _errors[m.file] = e.message;
        _queue.clear();
      } on PlatformException catch (e) {
        _errors[m.file] =
            e.message ??
            tr('No se pudo comprobar el archivo', 'Couldn\'t verify the file');
        _queue.clear();
      } on FileSystemException catch (e) {
        _errors[m.file] = tr(
          'No se pudo guardar: ${e.message}',
          'Couldn\'t save: ${e.message}',
        );
        _queue.clear();
      }
    }
    if (mounted) {
      setState(() {
        _active = null;
        _handle = null;
      });
    }
  }

  Future<void> _delete(ModelSpec m) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('¿Quitar ${m.title}?', 'Remove ${m.title}?')),
        content: Text(
          tr(
            'Se liberan ${_mb(m.bytes)}. Puedes volver a descargarlo cuando quieras.',
            'Frees ${_mb(m.bytes)}. You can download it again any time.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr('Cancelar', 'Cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: Palette.danger),
            child: Text(tr('Quitar', 'Remove')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    _store.delete(m);
    _changed = true;
    if (mounted) setState(() {});
  }

  Widget _trailing(ModelSpec m) {
    if (_active == m) {
      return TextButton(
        onPressed: () => _handle?.cancel(),
        child: Text(tr('Parar', 'Stop')),
      );
    }
    if (_queue.contains(m)) {
      return Text(
        tr('En cola', 'Queued'),
        style: TextStyle(color: Palette.muted),
      );
    }
    if (_store.installed(m)) {
      return IconButton(
        tooltip: tr('Quitar ${m.title}', 'Remove ${m.title}'),
        onPressed: _active == null ? () => _delete(m) : null,
        icon: const Icon(Icons.delete_outline),
      );
    }
    final partial = _store.partial(m);
    return OutlinedButton(
      onPressed: () => _enqueue([m]),
      child: Text(
        partial > 0 ? tr('Seguir', 'Resume') : tr('Descargar', 'Download'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final missingBasics = kModels
        .where((m) => m.basic && !_store.installed(m))
        .toList();
    final busy = _active != null || _queue.isNotEmpty;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.pop(context, _changed);
      },
      child: Scaffold(
        appBar: AppBar(title: Text(tr('Modelos', 'Models'))),
        body: ListView(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
              child: Text(
                tr(
                  'Los modelos hacen todo el trabajo dentro del teléfono. Se descargan '
                      'una sola vez (mejor con Wi-Fi) y se comprueba su huella SHA-256 '
                      'antes de usarlos. Tus canciones nunca se envían a ningún sitio.',
                  'The models do all the work on your phone. They\'re downloaded only once (Wi-Fi recommended) and their SHA-256 hash is checked before use. Your songs are never sent anywhere.',
                ),
                style: t.bodyMedium?.copyWith(color: Palette.muted),
              ),
            ),
            if (missingBasics.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: FilledButton.icon(
                  onPressed: busy ? null : () => _enqueue(missingBasics),
                  icon: const Icon(Icons.download_rounded),
                  label: Text(
                    tr(
                      'Descargar lo básico · '
                          '${_mb(missingBasics.fold(0, (a, m) => a + m.bytes))}',
                      'Download the basics · ${_mb(missingBasics.fold(0, (a, m) => a + m.bytes))}',
                    ),
                  ),
                ),
              ),
            for (final m in kModels)
              ListTile(
                title: Text(m.what),
                subtitle: _active == m
                    ? Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            LinearProgressIndicator(
                              value: _done >= m.bytes ? null : _done / m.bytes,
                              minHeight: 6,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              _done >= m.bytes
                                  ? tr(
                                      'Comprobando la huella…',
                                      'Checking the hash…',
                                    )
                                  : tr(
                                      '${_mb(_done)} de ${_mb(m.bytes)}',
                                      '${_mb(_done)} of ${_mb(m.bytes)}',
                                    ),
                              style: TextStyle(
                                color: Palette.muted,
                                fontFeatures: Palette.tabular,
                              ),
                            ),
                          ],
                        ),
                      )
                    : Text(
                        [
                          '${m.title} · ${_mb(m.bytes)}',
                          if (_store.installed(m)) tr('Instalado', 'Installed'),
                          if (_errors[m.file] != null) _errors[m.file]!,
                        ].join(' · '),
                        style: TextStyle(
                          color: _errors[m.file] != null
                              ? Palette.danger
                              : Palette.muted,
                          fontFeatures: Palette.tabular,
                        ),
                      ),
                trailing: _trailing(m),
              ),
            const SizedBox(height: 32),
          ],
        ),
      ),
    );
  }
}
