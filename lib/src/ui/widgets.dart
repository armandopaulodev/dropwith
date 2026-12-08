import 'package:flutter/material.dart';

import '../platform_bridge.dart';
import 'theme.dart';

/// "DropWith" com a segunda metade na cor de destaque.
class Wordmark extends StatelessWidget {
  const Wordmark({super.key, this.size = 22});

  final double size;

  @override
  Widget build(BuildContext context) {
    final c = context.dw;
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: 'Drop',
            style: TextStyle(color: c.text),
          ),
          TextSpan(
            text: 'With',
            style: TextStyle(color: c.accent),
          ),
        ],
      ),
      style: TextStyle(fontSize: size, fontWeight: FontWeight.w700),
    );
  }
}

const repositoryUrl = 'https://github.com/armandopaulodev/dropwith';

/// Rodape: "Powered by Aptrue" e a ligacao ao repositorio.
class PoweredBy extends StatelessWidget {
  const PoweredBy({super.key});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 20),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(
          'Powered by Aptrue',
          style: TextStyle(fontSize: 11.5, color: context.dw.disabled),
        ),
        IconButton(
          tooltip: 'Código no GitHub',
          onPressed: () async {
            final opened = await PlatformBridge.openUrl(repositoryUrl);
            if (!opened && context.mounted) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(const SnackBar(content: Text(repositoryUrl)));
            }
          },
          icon: Image.asset(
            'assets/github-mark.png',
            width: 18,
            height: 18,
            color: context.dw.dim,
            errorBuilder: (_, _, _) => const SizedBox(width: 18, height: 18),
          ),
        ),
      ],
    ),
  );
}

/// Quadrado arredondado com um icone, usado a esquerda das linhas.
class IconBadge extends StatelessWidget {
  const IconBadge(this.icon, {super.key, this.color, this.background});

  final IconData icon;
  final Color? color;
  final Color? background;

  @override
  Widget build(BuildContext context) {
    final c = context.dw;
    return AnimatedContainer(
      duration: context.motion(DwMotion.normal),
      width: 42,
      height: 42,
      decoration: BoxDecoration(
        color: background ?? c.accentSoft,
        borderRadius: BorderRadius.circular(DwRadius.medium),
      ),
      child: Icon(icon, size: 20, color: color ?? c.accent),
    );
  }
}

/// Ponto de estado com texto: o estado nunca depende so da cor.
class StatusLine extends StatelessWidget {
  const StatusLine(this.text, {super.key, required this.color, this.textColor});

  final String text;
  final Color color;
  final Color? textColor;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: const EdgeInsets.only(top: 5, right: 6),
        child: AnimatedContainer(
          duration: context.motion(DwMotion.normal),
          width: 7,
          height: 7,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
      ),
      Expanded(
        child: Text(
          text,
          style: TextStyle(fontSize: 12.5, color: textColor ?? context.dw.dim),
        ),
      ),
    ],
  );
}

/// Sinal a irradiar enquanto a procura de dispositivos esta activa. Parado
/// quando [active] e falso ou o sistema pede movimento reduzido.
class DiscoveryPulse extends StatefulWidget {
  const DiscoveryPulse({
    super.key,
    required this.active,
    required this.icon,
    this.size = 132,
  });

  final bool active;
  final IconData icon;
  final double size;

  @override
  State<DiscoveryPulse> createState() => _DiscoveryPulseState();
}

class _DiscoveryPulseState extends State<DiscoveryPulse>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 3200),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(DiscoveryPulse old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    final run = widget.active && !MediaQuery.disableAnimationsOf(context);
    if (run && !_controller.isAnimating) {
      _controller.repeat();
    } else if (!run && _controller.isAnimating) {
      _controller.stop();
      _controller.value = 0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.dw;
    return SizedBox.square(
      dimension: widget.size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (widget.active)
            Positioned.fill(
              child: CustomPaint(painter: _RingsPainter(_controller, c.accent)),
            ),
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: c.accentSoft,
              shape: BoxShape.circle,
            ),
            child: Icon(
              widget.icon,
              size: 24,
              color: widget.active ? c.accent : c.disabled,
            ),
          ),
        ],
      ),
    );
  }
}

class _RingsPainter extends CustomPainter {
  _RingsPainter(this.progress, this.color) : super(repaint: progress);

  final Animation<double> progress;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2;
    for (final offset in const [0.0, 0.5]) {
      final t = Curves.easeOutCubic.transform((progress.value + offset) % 1);
      canvas.drawCircle(
        center,
        radius * (0.3 + 0.7 * t),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = color.withValues(alpha: 0.7 * (1 - t)),
      );
    }
  }

  @override
  bool shouldRepaint(_RingsPainter old) => old.color != color;
}

/// Entrada curta (aparecer + deslizar) na primeira vez que e construido.
class Appear extends StatelessWidget {
  const Appear({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: 1),
    duration: context.motion(DwMotion.normal),
    curve: Curves.easeOutCubic,
    builder: (context, t, child) => Opacity(
      opacity: t,
      child: Transform.translate(offset: Offset(0, 8 * (1 - t)), child: child),
    ),
    child: child,
  );
}
