import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'vault.dart';

class AppIcon extends StatelessWidget {
  const AppIcon(this.package, {this.size = 40, super.key});

  final String package;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: FutureBuilder<Uint8List?>(
      future: Vault.icon(package),
      builder: (_, snapshot) {
        final bytes = snapshot.data;
        if (bytes != null) {
          return Image.memory(bytes, gaplessPlayback: true);
        }
        return snapshot.connectionState == ConnectionState.done
            ? Icon(Icons.android, size: size)
            : const SizedBox();
      },
    ),
  );
}
