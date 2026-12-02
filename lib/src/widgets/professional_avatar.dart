import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:http/http.dart' as http;

import '../theme.dart';

// ============================================================
// AVATAR PROFESIONAL — foto dari URL bila tersedia, fallback ke
// gradien deterministik + inisial. Foto diambil dari photo_intro_url
// yang disimpan di professional_credentials (DiceBear atau URL lain).
// ============================================================

class ProfessionalAvatar extends StatelessWidget {
  const ProfessionalAvatar({
    super.key,
    required this.displayName,
    this.radius = 30,
    this.photoUrl,
    this.profileId,
    this.borderRadius,
  });

  final String displayName;
  final double radius;

  /// URL foto profil profesional. Bila kosong/null, pakai gradien + inisial.
  final String? photoUrl;
  final String? profileId;
  final BorderRadius? borderRadius;

  static const _gradients = [
    [MalvaColors.plum, MalvaColors.orchid],
    [MalvaColors.seed, MalvaColors.orchid],
    [MalvaColors.mint, MalvaColors.seed],
    [MalvaColors.orchid, MalvaColors.pink],
    [MalvaColors.amber, MalvaColors.orchid],
  ];

  String get _initials {
    final cleaned = displayName
        .replaceAll(RegExp(r'^(dr\.?|dokter)\s+', caseSensitive: false), '')
        .trim();
    if (cleaned.isEmpty) return '?';
    final parts = cleaned.split(RegExp(r'\s+'));
    if (parts.length == 1) {
      return parts.first.characters.first.toUpperCase();
    }
    return (parts[0].characters.first + parts[1].characters.first)
        .toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final picture = _picture();
    final id = profileId;
    if (id == null || id.isEmpty) return picture;
    return InkWell(
      borderRadius: borderRadius ?? BorderRadius.circular(radius),
      onTap: () => Navigator.of(context)
          .pushNamed('/profile/professional', arguments: (id, displayName)),
      child: Tooltip(message: 'Info Profesional', child: picture),
    );
  }

  Widget _picture() {
    if (borderRadius != null) {
      return ClipRRect(
        borderRadius: borderRadius!,
        child: SizedBox(
          width: radius * 2,
          height: radius * 2,
          child: photoUrl != null && photoUrl!.isNotEmpty
              ? ProfessionalPhoto(
                  photoUrl: photoUrl!,
                  fit: BoxFit.cover,
                  fallback: _gradientTile(),
                )
              : _gradientTile(),
        ),
      );
    }
    // Jika ada URL foto, tampilkan gambar jaringan dengan fallback ke gradien.
    if (photoUrl != null && photoUrl!.isNotEmpty) {
      return CircleAvatar(
        radius: radius,
        backgroundColor: Colors.transparent,
        child: ClipOval(
          child: ProfessionalPhoto(
            photoUrl: photoUrl!,
            width: radius * 2,
            height: radius * 2,
            fit: BoxFit.cover,
            fallback: _gradientFallback(),
          ),
        ),
      );
    }
    return _gradientFallback();
  }

  Widget _gradientTile() => Container(
        alignment: Alignment.center,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: _gradients[displayName.hashCode.abs() % _gradients.length],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        child: Text(_initials,
            style: TextStyle(
                fontFamily: 'Roboto',
                color: Colors.white,
                fontWeight: FontWeight.w900,
                fontSize: radius * .7)),
      );

  Widget _gradientFallback() {
    final hash = displayName.hashCode.abs();
    final gradient = _gradients[hash % _gradients.length];
    return CircleAvatar(
      radius: radius,
      backgroundColor: Colors.transparent,
      child: Container(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: LinearGradient(
            colors: gradient,
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        alignment: Alignment.center,
        child: Text(
          _initials,
          style: TextStyle(
            fontFamily: 'Roboto',
            color: Colors.white,
            fontWeight: FontWeight.w900,
            fontSize: radius * 0.7,
          ),
        ),
      ),
    );
  }
}

/// True bila URL mengarah ke gambar SVG (mis. avatar DiceBear default yang
/// di-generate backend saat profesional belum unggah foto). Flutter tidak
/// bisa mendekode SVG lewat Image.network, jadi URL seperti ini wajib
/// dirender lewat flutter_svg — kalau tidak, avatar profesional selalu
/// jatuh ke fallback inisial di sisi pasien.
bool isSvgPhotoUrl(String url) {
  final path = url.toLowerCase().split('?').first;
  return path.endsWith('.svg') || path.endsWith('/svg');
}

/// Foto profil profesional dari URL jaringan.
/// - URL raster (png/jpg/webp): [Image.network] dengan fallback bila gagal.
/// - URL SVG: byte diunduh via HTTP lalu dirender [SvgPicture.memory].
/// [fallback] dipakai saat URL kosong, gambar gagal dimuat, atau masih loading.
class ProfessionalPhoto extends StatefulWidget {
  const ProfessionalPhoto({
    super.key,
    required this.photoUrl,
    this.width,
    this.height,
    this.fit = BoxFit.cover,
    this.fallback = const SizedBox.shrink(),
  });

  final String photoUrl;
  final double? width;
  final double? height;
  final BoxFit fit;
  final Widget fallback;

  @override
  State<ProfessionalPhoto> createState() => _ProfessionalPhotoState();
}

class _ProfessionalPhotoState extends State<ProfessionalPhoto> {
  static final _svgCache = <String, Uint8List>{};
  Uint8List? _svg;

  @override
  void initState() {
    super.initState();
    _loadSvg();
  }

  @override
  void didUpdateWidget(ProfessionalPhoto oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.photoUrl != widget.photoUrl) _loadSvg();
  }

  Future<void> _loadSvg() async {
    final url = widget.photoUrl;
    _svg = _svgCache[url];
    if (_svg != null || !isSvgPhotoUrl(url)) return;
    try {
      final response =
          await http.get(Uri.parse(url)).timeout(const Duration(seconds: 12));
      if (response.statusCode != 200 || response.bodyBytes.isEmpty) return;
      final bytes = response.bodyBytes;
      if (_svgCache.length >= 48) _svgCache.remove(_svgCache.keys.first);
      _svgCache[url] = bytes;
      if (mounted && widget.photoUrl == url) setState(() => _svg = bytes);
    } on Object {
      // Unavailable profile photos use the existing avatar fallback.
    }
  }

  @override
  Widget build(BuildContext context) {
    final url = widget.photoUrl;
    if (url.isEmpty) return widget.fallback;
    if (isSvgPhotoUrl(url)) {
      final bytes = _svg;
      return bytes == null
          ? widget.fallback
          : SvgPicture.memory(
              bytes,
              width: widget.width,
              height: widget.height,
              fit: widget.fit,
              placeholderBuilder: (_) => widget.fallback,
              errorBuilder: (_, __, ___) => widget.fallback,
            );
    }
    return Image.network(
      url,
      width: widget.width,
      height: widget.height,
      fit: widget.fit,
      gaplessPlayback: true,
      errorBuilder: (_, __, ___) => widget.fallback,
      frameBuilder: (_, image, frame, synchronous) =>
          synchronous || frame != null ? image : widget.fallback,
    );
  }
}
