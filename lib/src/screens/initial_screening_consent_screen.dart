import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/providers.dart';
import '../theme.dart';

const symptomsGradient = LinearGradient(
  colors: [Color(0xFF4A2667), Color(0xFFB85FD0), Color(0xFFE99AE9)],
  begin: Alignment.topCenter,
  end: Alignment.bottomCenter,
);

class InitialScreeningConsentScreen extends ConsumerWidget {
  const InitialScreeningConsentScreen({
    super.key,
    required this.onAgree,
    required this.onSkip,
  });

  final VoidCallback onAgree;
  final VoidCallback onSkip;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      body: Container(
        width: double.infinity,
        decoration: const BoxDecoration(
          gradient: symptomsGradient,
        ),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              children: [
                const Spacer(),
                const Icon(Icons.local_florist_rounded,
                    color: Colors.white, size: 54),
                const SizedBox(height: 20),
                Text(
                  'Asesmen Gejala',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w900,
                      ),
                ),
                const SizedBox(height: 8),
                Text(
                  'WHO-5 untuk skrining awal',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        color: Colors.white.withValues(alpha: 0.9),
                        fontWeight: FontWeight.w700,
                      ),
                ),
                const SizedBox(height: 26),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(18),
                    child: Column(
                      children: [
                        const Text(
                          'Apakah kamu bersedia menjawab pertanyaan agar profesional bisa memahami kebutuhan awalmu?',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                              fontWeight: FontWeight.w900, fontSize: 17),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          'Mulai dengan 5 pertanyaan WHO-5 tentang kesejahteraan selama 2 minggu terakhir. Bila perlu, lanjutkan dengan 21 pertanyaan DASS-21. Ini adalah skrining, bukan diagnosis. Hasil tersimpan dan dapat dibagikan kepada profesional sesuai persetujuanmu.',
                          textAlign: TextAlign.center,
                          style: Theme.of(context)
                              .textTheme
                              .bodyMedium
                              ?.copyWith(color: Colors.black54),
                        ),
                        const SizedBox(height: 18),
                        FilledButton.icon(
                          onPressed: onAgree,
                          icon: const Icon(Icons.check_rounded),
                          label: const Text('Saya setuju'),
                        ),
                        const SizedBox(height: 10),
                        OutlinedButton(
                          onPressed: () {
                            ref
                                .read(malvaStoreProvider.notifier)
                                .skipInitialScreening();
                            onSkip();
                          },
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size.fromHeight(50),
                            foregroundColor: MalvaColors.plum,
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(16)),
                          ),
                          child: const Text('Skip'),
                        ),
                      ],
                    ),
                  ),
                ),
                const Spacer(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
