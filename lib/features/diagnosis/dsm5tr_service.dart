import 'dart:convert';

import 'package:flutter/services.dart';

class ClinicalDiagnosis {
  const ClinicalDiagnosis({
    required this.code,
    required this.codeClean,
    required this.title,
    required this.keywords,
    required this.type,
    this.indonesianTitle,
    this.previousEntry,
  });

  factory ClinicalDiagnosis.fromJson(Map<String, dynamic> json) =>
      ClinicalDiagnosis(
        code: json['code'] as String,
        codeClean: json['code_clean'] as String,
        title: json['title'] as String,
        keywords: List<String>.unmodifiable(json['keywords'] as List),
        type: json['type'] as String,
        indonesianTitle: json['title_id'] as String?,
      );

  final String code;
  final String codeClean;
  final String title;
  final List<String> keywords;
  final String type;
  final String? indonesianTitle;
  final String? previousEntry;
  String get summaryEntry => previousEntry ?? '$code - $title';
  String get system => 'http://hl7.org/fhir/sid/icd-10-cm';

  Map<String, dynamic> toJson() => {
        'code': code,
        'code_clean': codeClean,
        'title': title,
        'keywords': keywords,
        'type': type,
        'system': system,
      };
}

class Dsm5trService {
  static const _assetPath = 'assets/data/dsm5tr_id_en.json';
  static const _resultLimit = 25;
  static final _codeSeparators = RegExp(r'[.\s]');
  static List<ClinicalDiagnosis>? _catalog;
  static Future<List<ClinicalDiagnosis>>? _loading;

  Future<List<ClinicalDiagnosis>> load() async {
    final cached = _catalog;
    if (cached != null) return cached;
    final request = _loading ??= _loadAsset();
    try {
      return _catalog = await request;
    } finally {
      if (identical(_loading, request)) _loading = null;
    }
  }

  static Future<List<ClinicalDiagnosis>> _loadAsset() async {
    final rows =
        jsonDecode(await rootBundle.loadString(_assetPath, cache: false))
            as List;
    return List<ClinicalDiagnosis>.unmodifiable(
      rows.map(
          (row) => ClinicalDiagnosis.fromJson(row as Map<String, dynamic>)),
    );
  }

  Future<List<ClinicalDiagnosis>> search(String query) async {
    final catalog = await load();
    final normalized = query.trim().toLowerCase();
    if (normalized.isEmpty) {
      return catalog.take(_resultLimit).toList(growable: false);
    }

    final code = normalized.replaceAll(_codeSeparators, '').toUpperCase();
    final codeMatches = <ClinicalDiagnosis>[];
    final exactMatches = <ClinicalDiagnosis>[];
    final partialMatches = <ClinicalDiagnosis>[];
    for (final item in catalog) {
      if (code.isNotEmpty && item.codeClean.startsWith(code)) {
        codeMatches.add(item);
        continue;
      }
      final title = item.title.toLowerCase();
      final keywords = item.keywords.map((keyword) => keyword.toLowerCase());
      if (title == normalized || keywords.contains(normalized)) {
        exactMatches.add(item);
      } else if (title.contains(normalized) ||
          keywords.any((keyword) => keyword.contains(normalized))) {
        partialMatches.add(item);
      }
    }
    return [
      ...codeMatches,
      ...exactMatches,
      ...partialMatches,
    ].take(_resultLimit).toList(growable: false);
  }
}
