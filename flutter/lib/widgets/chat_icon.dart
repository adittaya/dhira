import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// Renders the workspace's vector chat/project icon keys.
/// Unknown keys fall back to a neutral Material icon.
class ChatIcon extends StatelessWidget {
  const ChatIcon(this.iconKey, {this.size = 20, super.key});

  static const Set<String> keys = <String>{
    'pin',
    'rocket',
    'clapperboard',
    'chart',
    'brain',
    'palette',
  };

  final String iconKey;
  final double size;

  @override
  Widget build(BuildContext context) {
    final key = keys.contains(iconKey) ? iconKey : 'rocket';
    return SvgPicture.asset(
      'assets/icons/$key.svg',
      width: size,
      height: size,
      fit: BoxFit.contain,
    );
  }
}
