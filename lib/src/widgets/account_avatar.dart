import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models.dart';
import '../platform/platform_providers.dart';
import '../providers/providers.dart';
import '../services/malva_api_client.dart';
import '../theme.dart';
import 'professional_avatar.dart';

const profileAvatarAssets = [
  'assets/reference/avatar-1.png',
  'assets/reference/avatar-2.png',
  'assets/reference/avatar-3.png',
  'assets/reference/avatar-4.png',
  'assets/reference/avatar-5.png',
];
const defaultProfileAvatar = 'default';

String profileAvatarKey(String userId) => 'profile.avatar.$userId';

final patientAvatarProvider =
    FutureProvider.family<String?, String>((ref, userId) async {
  final storage = ref.watch(secureStoreProvider);
  final session = ref.watch(currentSessionProvider);
  final api = ref.watch(apiClientProvider);
  var active = true;
  ref.onDispose(() => active = false);
  bool ownsRequest() {
    if (!active) return false;
    final current = ref.read(currentSessionProvider);
    return current?.role == UserRole.patient &&
        current?.backendUserId == userId &&
        current?.accessToken == session?.accessToken;
  }

  final local = await storage.read(profileAvatarKey(userId));
  if (!active) return local;
  final token = session?.accessToken;
  if (session?.role != UserRole.patient ||
      session?.backendUserId != userId ||
      token == null ||
      token.isEmpty ||
      !ownsRequest()) return local;
  try {
    var remote = await api.fetchPatientAvatar(accessToken: token);
    // A legacy device may initialize an absent avatar, never overwrite one
    // selected more recently on another device.
    if (!ownsRequest()) return local;
    if (remote == null && local != null) {
      remote = await api.savePatientAvatar(
          accessToken: token, avatar: local, onlyIfMissing: true);
    }
    return remote ?? local;
  } on Object {
    return local;
  }
});

final _linkedPatientAvatarProvider = FutureProvider.autoDispose
    .family<String?, (String, String)>((ref, key) async {
  final (viewerId, patientId) = key;
  final owner = ref.watch(currentSessionProvider.select((viewer) =>
      viewer == null
          ? null
          : (viewer.role, viewer.backendUserId ?? viewer.identifier)));
  final viewer = ref.read(currentSessionProvider);
  final token = viewer?.accessToken;
  if (owner != (UserRole.professional, viewerId) ||
      token?.isNotEmpty != true ||
      patientId.isEmpty) return null;
  ref.keepAlive();
  return ref.watch(apiClientProvider).fetchPatientAvatar(
        accessToken: token!,
        patientId: patientId,
      );
});

class LinkedPatientAvatar extends ConsumerWidget {
  const LinkedPatientAvatar({
    super.key,
    required this.patientId,
    required this.displayName,
    this.radius = 26,
    this.borderRadius,
    this.openProfile = true,
  });

  final String patientId;
  final String displayName;
  final double radius;
  final double? borderRadius;
  final bool openProfile;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final viewer = ref.watch(currentSessionProvider);
    final viewerId = viewer?.backendUserId ?? viewer?.identifier ?? '';
    final avatar =
        viewer?.role == UserRole.patient && viewer?.backendUserId == patientId
            ? ref.watch(patientAvatarProvider(patientId)).valueOrNull
            : viewer?.role == UserRole.professional && viewerId.isNotEmpty
                ? ref
                    .watch(_linkedPatientAvatarProvider((viewerId, patientId)))
                    .valueOrNull
                : null;
    return PatientAvatar(
      displayName: displayName,
      avatar: avatar,
      profileId: openProfile && viewer?.role == UserRole.professional
          ? patientId
          : null,
      radius: radius,
      borderRadius:
          borderRadius == null ? null : BorderRadius.circular(borderRadius!),
    );
  }
}

/// A patient identity shared only through authenticated pair-scoped reads.
class PatientAvatar extends StatefulWidget {
  const PatientAvatar(
      {super.key,
      required this.displayName,
      this.avatar,
      this.profileId,
      this.radius = 26,
      this.borderRadius});
  final String displayName;
  final String? avatar;
  final String? profileId;
  final double radius;
  final BorderRadius? borderRadius;

  @override
  State<PatientAvatar> createState() => _PatientAvatarState();
}

class _PatientAvatarState extends State<PatientAvatar> {
  MemoryImage? _uploaded;

  @override
  void initState() {
    super.initState();
    _decode();
  }

  @override
  void didUpdateWidget(PatientAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.avatar != widget.avatar) _decode();
  }

  void _decode() {
    final value = widget.avatar;
    _uploaded = null;
    if (value == null ||
        value == defaultProfileAvatar ||
        profileAvatarAssets.contains(value)) return;
    try {
      _uploaded = MemoryImage(base64Decode(value));
    } on FormatException {
      // Missing or invalid photos use the identity fallback.
    }
  }

  @override
  Widget build(BuildContext context) {
    final radius = widget.radius;
    final avatar = widget.avatar;
    final shape = widget.borderRadius ?? BorderRadius.circular(radius);
    final fallback = ProfessionalAvatar(
        displayName: widget.displayName, radius: radius, borderRadius: shape);
    final uploaded = _uploaded;
    final picture = switch (avatar) {
      defaultProfileAvatar => ColoredBox(
          color: const Color(0xffecd7f4),
          child: Icon(Icons.person_rounded,
              color: MalvaColors.plum, size: radius * 1.2)),
      final String asset when profileAvatarAssets.contains(asset) =>
        Image.asset(asset, fit: BoxFit.cover, gaplessPlayback: true),
      _ when uploaded != null => Image(
          image: uploaded,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => fallback),
      _ => fallback,
    };
    final tile = SizedBox.square(
        dimension: radius * 2,
        child: ClipRRect(borderRadius: shape, child: picture));
    final id = widget.profileId;
    if (id == null || id.isEmpty) return tile;
    return InkWell(
      borderRadius: shape,
      onTap: () => Navigator.of(context)
          .pushNamed('/profile/clinical', arguments: (id, widget.displayName)),
      child: Tooltip(message: 'Profil Klinis', child: tile),
    );
  }
}

final _professionalPhotoProvider = FutureProvider.autoDispose
    .family<String?, (MalvaApiClient, String)>((ref, request) async {
  ref.watch(professionalProfileRevisionProvider);
  final (api, token) = request;
  return (await api.getMyCredentials(accessToken: token))?.photoIntroUrl;
});

class AccountAvatar extends ConsumerWidget {
  const AccountAvatar({
    super.key,
    this.session,
    this.apiClient,
    this.avatar,
    this.size = 36,
  });

  final AuthSession? session;
  final MalvaApiClient? apiClient;
  final String? avatar;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = session ?? ref.watch(currentSessionProvider);
    final userId = current?.backendUserId;
    final token = current?.accessToken;
    final professional = current?.role == UserRole.professional;
    final neutralAvatar = ColoredBox(
      color: const Color(0xffecd7f4),
      child: Center(
        child: Icon(Icons.person_rounded,
            color: MalvaColors.plum, size: size * .61),
      ),
    );
    final fallback = professional
        ? ColoredBox(
            color: const Color(0xfff3e9f8),
            child: Center(
              child: Icon(Icons.person_outline,
                  color: MalvaColors.seed, size: size * .61),
            ),
          )
        : Image.asset(profileAvatarAssets.first, fit: BoxFit.cover);

    Widget picture = fallback;
    if (professional && token != null && token.isNotEmpty) {
      final api = apiClient ?? ref.watch(apiClientProvider);
      final url = api == null
          ? null
          : ref.watch(_professionalPhotoProvider((api, token))).valueOrNull;
      if (url != null && url.isNotEmpty) {
        picture = ProfessionalPhoto(
          photoUrl: url,
          fallback: fallback,
          width: size,
          height: size,
        );
      }
    } else if (!professional) {
      final selected = avatar ??
          (userId == null
              ? null
              : ref.watch(patientAvatarProvider(userId)).valueOrNull);
      if (selected == defaultProfileAvatar) {
        picture = neutralAvatar;
      } else if (selected != null && profileAvatarAssets.contains(selected)) {
        picture = Image.asset(selected, fit: BoxFit.cover);
      } else if (selected != null) {
        try {
          picture = PatientAvatar(
            displayName: current?.displayName ?? '',
            avatar: selected,
            radius: size / 2,
          );
        } on FormatException {
          picture = fallback;
        }
      }
    }
    return SizedBox.square(dimension: size, child: ClipOval(child: picture));
  }
}
