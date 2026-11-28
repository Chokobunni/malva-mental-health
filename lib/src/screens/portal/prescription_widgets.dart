import 'package:flutter/material.dart';
import 'package:qr/qr.dart';

import '../../models.dart';

const prescriptionPurple = Color(0xff863b90);
const prescriptionGreen = Color(0xff299f88);
const prescriptionBackground = Color(0xfff5f7f9);
const prescriptionHeader = Color(0xff772f80);
const prescriptionMuted = Color(0xff647486);
const prescriptionTint = Color(0xfff4eaf6);

AppBar prescriptionAppBar({
  required String title,
  String? subtitle,
  bool detail = false,
  VoidCallback? onBack,
}) =>
    AppBar(
      centerTitle: true,
      toolbarHeight: subtitle == null ? 72 : 80,
      backgroundColor: prescriptionHeader,
      foregroundColor: Colors.white,
      titleTextStyle:
          const TextStyle(fontFamily: 'Roboto', color: Colors.white),
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(26)),
      ),
      leading: onBack == null ? null : BackButton(onPressed: onBack),
      title: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (detail && subtitle != null)
            Text(subtitle,
                style: const TextStyle(
                    fontSize: 11, letterSpacing: .7, color: Color(0xfff0daee))),
          Text(title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style:
                  const TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
          if (!detail && subtitle != null)
            Text(subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13, color: Color(0xfff0daee))),
        ],
      ),
    );

class PrescriptionBottle extends StatelessWidget {
  const PrescriptionBottle({super.key, this.size = 44});
  final double size;
  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: const Color(0xffefecfa),
          borderRadius: BorderRadius.circular(15),
        ),
        child: Image.asset('assets/prescription/bottle.png',
            width: size * .62, height: size * .62),
      );
}

class PrescriptionTag extends StatelessWidget {
  const PrescriptionTag(
      {super.key,
      required this.label,
      this.color = prescriptionHeader,
      this.background = prescriptionTint});
  final String label;
  final Color color, background;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
            color: background, borderRadius: BorderRadius.circular(30)),
        child: Text(label,
            textAlign: TextAlign.center,
            style: TextStyle(
                color: color, fontSize: 11, fontWeight: FontWeight.w800)),
      );
}

class PrescriptionFooter extends StatelessWidget {
  const PrescriptionFooter(
      {super.key,
      required this.label,
      required this.icon,
      this.onPressed,
      this.error,
      this.busy = false,
      this.trailingIcon = false,
      this.keyForButton});
  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final String? error;
  final bool busy, trailingIcon;
  final Key? keyForButton;
  @override
  Widget build(BuildContext context) => Material(
        color: Colors.white,
        child: SafeArea(
          top: false,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
                15, 13, 15, 10 + MediaQuery.viewInsetsOf(context).bottom),
            child: Align(
                heightFactor: 1,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 620),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (error != null)
                        Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Text(error!,
                                style:
                                    const TextStyle(color: Color(0xffa92338)))),
                      FilledButton(
                        key: keyForButton,
                        onPressed: busy ? null : onPressed,
                        style: FilledButton.styleFrom(
                          backgroundColor: prescriptionPurple,
                          disabledBackgroundColor: const Color(0xffdfe6ee),
                          disabledForegroundColor: const Color(0xff738398),
                          minimumSize: const Size.fromHeight(48),
                          textStyle: const TextStyle(fontFamily: 'Roboto'),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(15)),
                        ),
                        child: busy
                            ? const SizedBox.square(
                                dimension: 19,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2))
                            : Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                    if (!trailingIcon) ...[
                                      Icon(icon, size: 21),
                                      const SizedBox(width: 8)
                                    ],
                                    Flexible(
                                        child: Text(label,
                                            textAlign: TextAlign.center,
                                            style: const TextStyle(
                                                fontSize: 15,
                                                fontWeight: FontWeight.w800))),
                                    if (trailingIcon) ...[
                                      const SizedBox(width: 8),
                                      Icon(icon, size: 21)
                                    ],
                                  ]),
                      ),
                    ],
                  ),
                )),
          ),
        ),
      );
}

/// Binds asynchronous prescription work to the account that opened the page.
class PrescriptionAccountGuard {
  PrescriptionAccountGuard(this.supplied, AuthSession? active)
      : _bound = active != null,
        _opening = supplied ?? active;
  final AuthSession? supplied;
  bool _bound;
  AuthSession? _opening;
  String? owner(AuthSession? value) => value == null
      ? null
      : '${value.role.name}|${value.backendUserId ?? value.identifier}';
  AuthSession? session(AuthSession? active) {
    if (_opening == null && active != null) _opening = active;
    if (active != null) _bound = true;
    if (_bound && owner(active) != owner(_opening)) return null;
    return active ?? supplied;
  }

  bool current(AuthSession? active) => session(active) != null;
}

class PrescriptionPanel extends StatelessWidget {
  const PrescriptionPanel(
      {super.key,
      required this.child,
      this.color = Colors.white,
      this.padding = const EdgeInsets.all(18)});
  final Widget child;
  final Color color;
  final EdgeInsets padding;
  @override
  Widget build(BuildContext context) => Container(
      padding: padding,
      decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: const Color(0xffe6e5eb)),
          boxShadow: const [
            BoxShadow(
                color: Color(0x07000000), blurRadius: 8, offset: Offset(0, 3))
          ]),
      child: Material(type: MaterialType.transparency, child: child));
}

class PrescriptionStatus extends StatelessWidget {
  const PrescriptionStatus({super.key, required this.status});
  final String status;
  @override
  Widget build(BuildContext context) {
    final issued = status == 'issued';
    return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
            color: issued ? const Color(0xffe3f6f0) : const Color(0xfffff3cf),
            borderRadius: BorderRadius.circular(30)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(issued ? Icons.check_circle_outline : Icons.schedule,
              size: 16,
              color:
                  issued ? const Color(0xff126e58) : const Color(0xff795917)),
          const SizedBox(width: 5),
          Flexible(
              child: Text(issued ? 'Diterbitkan' : 'Draft',
                  style: TextStyle(
                      color: issued
                          ? const Color(0xff126e58)
                          : const Color(0xff795917),
                      fontSize: 12,
                      fontWeight: FontWeight.w800)))
        ]));
  }
}

class PrescriptionQr extends StatelessWidget {
  const PrescriptionQr({super.key, required this.value, this.size = 110});
  final String value;
  final double size;
  @override
  Widget build(BuildContext context) => Semantics(
      label: 'QR verifikasi resep',
      image: true,
      child: CustomPaint(
          size: Size.square(size), painter: _PrescriptionQrPainter(value)));
}

class _PrescriptionQrPainter extends CustomPainter {
  _PrescriptionQrPainter(this.value)
      : image = QrImage(QrCode.fromData(
            data: value, errorCorrectLevel: QrErrorCorrectLevel.M));
  final String value;
  final QrImage image;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final unit = size.shortestSide / (image.moduleCount + 8);
    final paint = Paint()
      ..color = const Color(0xff212833)
      ..isAntiAlias = false;
    for (var row = 0; row < image.moduleCount; row++) {
      for (var col = 0; col < image.moduleCount; col++) {
        if (image.isDark(row, col))
          canvas.drawRect(
              Rect.fromLTWH((col + 4) * unit, (row + 4) * unit, unit, unit),
              paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _PrescriptionQrPainter old) =>
      old.value != value;
}

Future<bool> confirmPrescriptionDelete(BuildContext context) => showDialog<
        bool>(
    context: context,
    builder: (context) => AlertDialog(
            title: const Text('Hapus resep ini?'),
            content: const Text(
                'Resep akan dihapus dari daftar dan obatnya dihentikan. Riwayat dosis yang sudah dicatat tetap tersimpan.'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Batal')),
              FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  style: FilledButton.styleFrom(
                      backgroundColor: Colors.red.shade700,
                      minimumSize: const Size(0, 48)),
                  child: const Text('Hapus Resep'))
            ])).then((value) => value ?? false);
