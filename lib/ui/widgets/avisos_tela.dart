import 'dart:async';
import 'package:flutter/material.dart';
import '../../core/avisos.dart';

/// Desenha os [avisos] por cima de qualquer tela (inclusive janelas), então
/// eles continuam lá depois de "voltar". Fica no alto: embaixo estão o botão
/// flutuante e a barra da música.
class AvisosTela extends StatelessWidget {
  final Widget child;
  const AvisosTela({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        child,
        Positioned(
          top: MediaQuery.paddingOf(context).top + kToolbarHeight + 8,
          left: 12,
          right: 12,
          child: ListenableBuilder(
            listenable: avisos,
            builder: (_, _) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final a in avisos.lista) _Cartao(a, key: ObjectKey(a)),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _Cartao extends StatefulWidget {
  final Aviso aviso;
  const _Cartao(this.aviso, {super.key});
  @override
  State<_Cartao> createState() => _CartaoState();
}

class _CartaoState extends State<_Cartao> {
  Timer? _some;
  TipoAviso? _tipo;

  // o que está andando fica até acabar; o erro, até a pessoa fechar
  void _relogio() {
    final a = widget.aviso;
    if (a.tipo == _tipo) return;
    _tipo = a.tipo;
    _some?.cancel();
    final tempo = switch (a.tipo) {
      TipoAviso.ok => Duration(milliseconds: a.desfazer == null ? 3500 : 8000),
      TipoAviso.espera => const Duration(seconds: 12),
      _ => null,
    };
    if (tempo != null) _some = Timer(tempo, () => avisos.fechar(a));
  }

  @override
  void initState() {
    super.initState();
    _relogio();
  }

  @override
  void didUpdateWidget(_Cartao old) {
    super.didUpdateWidget(old);
    _relogio();
  }

  @override
  void dispose() {
    _some?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.aviso;
    final s = Theme.of(context).colorScheme;
    final cor = switch (a.tipo) {
      TipoAviso.andando => s.outlineVariant,
      TipoAviso.ok => Colors.green.shade600,
      TipoAviso.espera => Colors.orange.shade700,
      TipoAviso.erro => s.error,
    };
    final fecha = a.tipo == TipoAviso.erro || a.tipo == TipoAviso.espera;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Material(
          elevation: 6,
          color: s.surfaceContainerHigh,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: cor),
          ),
          child: Padding(
            padding: EdgeInsets.fromLTRB(14, 4, fecha || a.desfazer != null ? 4 : 16, 4),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 40),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (a.tipo == TipoAviso.andando)
                    const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2.5),
                    )
                  else
                    Icon(
                      switch (a.tipo) {
                        TipoAviso.ok => Icons.check_circle,
                        TipoAviso.espera => Icons.cloud_off_outlined,
                        _ => Icons.error,
                      },
                      size: 20,
                      color: cor,
                    ),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        a.texto,
                        style: TextStyle(color: s.onSurface, fontWeight: FontWeight.w500),
                      ),
                    ),
                  ),
                  if (a.desfazer != null)
                    TextButton(
                      onPressed: a.desfazer,
                      child: const Text('Desfazer'),
                    ),
                  if (fecha)
                    // sem tooltip: aqui não há Overlay (fica acima das telas)
                    IconButton(
                      icon: const Icon(Icons.close, size: 18, semanticLabel: 'Fechar aviso'),
                      onPressed: () => avisos.fechar(a),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Faixa da tela inicial: o que ainda não chegou na nuvem.
class SemRespostaNuvem extends StatelessWidget {
  const SemRespostaNuvem({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: avisos,
    builder: (context, _) {
      final n = avisos.pendentes;
      if (n == 0) return const SizedBox.shrink();
      final s = Theme.of(context).colorScheme;
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
        child: Row(
          children: [
            Icon(Icons.cloud_off_outlined, size: 18, color: s.onSurfaceVariant),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '${n == 1 ? '1 mudança guardada' : '$n mudanças guardadas'} neste '
                'aparelho, esperando a conexão com a nuvem.',
                style: TextStyle(color: s.onSurfaceVariant),
              ),
            ),
          ],
        ),
      );
    },
  );
}
