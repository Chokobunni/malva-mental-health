import 'package:flutter/material.dart';

Future<bool> showDeleteConfirmation(
  BuildContext context, {
  required String title,
  required String description,
  String confirmLabel = 'Hapus',
  Widget Function(Widget dialog)? protect,
}) async {
  const danger = Color(0xffc71919);
  const ink = Color(0xff201e22);
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(14));
  return await showDialog<bool>(
        context: context,
        builder: (context) {
          final dialog = Dialog(
            backgroundColor: Colors.white,
            insetPadding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 24),
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(32)),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const CircleAvatar(
                    radius: 27,
                    backgroundColor: Color(0xfffce8e8),
                    child: Icon(Icons.delete_outline_rounded,
                        color: danger, size: 26),
                  ),
                  const SizedBox(height: 18),
                  Text(title,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: ink,
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                      )),
                  const SizedBox(height: 12),
                  Text(description,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: ink,
                        fontSize: 15,
                        height: 1.5,
                      )),
                  const SizedBox(height: 26),
                  Row(children: [
                    Expanded(
                        flex: 2,
                        child: OutlinedButton(
                          onPressed: () => Navigator.pop(context, false),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: ink,
                            shape: shape,
                            minimumSize: const Size(0, 48),
                            side: const BorderSide(color: ink),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                          ),
                          child: const Text('Batal',
                              style: TextStyle(fontWeight: FontWeight.w700)),
                        )),
                    const SizedBox(width: 12),
                    Expanded(
                        flex: 3,
                        child: FilledButton(
                          onPressed: () => Navigator.pop(context, true),
                          style: FilledButton.styleFrom(
                            foregroundColor: Colors.white,
                            backgroundColor: danger,
                            shape: shape,
                            minimumSize: const Size(0, 48),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                          ),
                          child: Text(confirmLabel,
                              textAlign: TextAlign.center,
                              style:
                                  const TextStyle(fontWeight: FontWeight.w700)),
                        )),
                  ]),
                ]),
              ),
            ),
          );
          return protect?.call(dialog) ?? dialog;
        },
      ) ??
      false;
}
