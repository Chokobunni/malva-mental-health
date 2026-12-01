import 'package:flutter/material.dart';

import '../theme.dart';
import 'malva_components.dart';

String? genderLabel(String? value) => switch (value) {
      'female' => 'Perempuan',
      'male' => 'Laki-laki',
      'other' => 'Lainnya',
      _ => null,
    };

class ProfileGenderPill extends StatelessWidget {
  const ProfileGenderPill(this.gender, {super.key});

  final String? gender;

  @override
  Widget build(BuildContext context) {
    final label = genderLabel(gender);
    if (label == null) return const SizedBox.shrink();
    return StatusPill(
      label: label,
      icon: switch (gender) {
        'female' => Icons.female,
        'male' => Icons.male,
        _ => Icons.person_outline,
      },
      color: switch (gender) {
        'female' => const Color(0xff992d69),
        'male' => const Color(0xff245bb5),
        _ => MalvaColors.plum,
      },
    );
  }
}

class ProfileGenderPicker extends StatelessWidget {
  const ProfileGenderPicker({
    super.key,
    required this.value,
    required this.onChanged,
    this.femaleFirst = true,
  });

  final String? value;
  final ValueChanged<String>? onChanged;
  final bool femaleFirst;

  @override
  Widget build(BuildContext context) {
    final options = femaleFirst ? ['female', 'male'] : ['male', 'female'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Jenis Kelamin',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
        const SizedBox(height: 10),
        Row(children: [
          for (var i = 0; i < options.length; i++) ...[
            if (i > 0) const SizedBox(width: 10),
            Expanded(child: _choice(options[i])),
          ],
        ]),
        if (value == 'other') ...[
          const SizedBox(height: 8),
          const ProfileGenderPill('other'),
        ],
      ],
    );
  }

  Widget _choice(String option) {
    final selected = value == option;
    final color = selected ? MalvaColors.seed : const Color(0xff465260);
    return Semantics(
      selected: selected,
      child: OutlinedButton(
        onPressed: onChanged == null ? null : () => onChanged!(option),
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 14),
          foregroundColor: color,
          backgroundColor:
              selected ? const Color(0xfff5edf9) : const Color(0xfffcfbfd),
          side: BorderSide(
            color: selected ? MalvaColors.seed : const Color(0xffdadbe0),
            width: selected ? 2 : 1,
          ),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(option == 'female' ? Icons.female : Icons.male, size: 19),
          const SizedBox(width: 4),
          Flexible(
              child: Text(genderLabel(option)!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontWeight:
                          selected ? FontWeight.w800 : FontWeight.w600))),
        ]),
      ),
    );
  }
}
