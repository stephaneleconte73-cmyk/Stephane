import 'dart:io';
import 'package:flutter/material.dart';
import 'data/database.dart';

const int kMaxCopies = 999;
const List<String> kGrades = ['UNC', 'CIR', 'BU', 'BE'];

String centsToInput(int? cents) {
  if (cents == null) return '';
  final euros = cents / 100.0;
  if (euros == euros.roundToDouble()) {
    return euros.toStringAsFixed(2).replaceAll('.', ',');
  }
  return euros.toStringAsFixed(2).replaceAll('.', ',');
}

/// Retourne `null` si vide, lève `FormatException` si invalide.
int? parseCents(String raw) {
  final cleaned = raw
      .replaceAll('€', '')
      .replaceAll('\$', '')
      .replaceAll(' ', '')
      .replaceAll('\u00A0', '')
      .replaceAll(',', '.')
      .trim();
  if (cleaned.isEmpty) return null;
  final value = double.tryParse(cleaned);
  if (value == null || value.isNaN || value.isInfinite || value < 0) {
    throw const FormatException('Montant invalide');
  }
  return (value * 100).round();
}

String currencySymbol(String currency) {
  switch (currency.toUpperCase()) {
    case 'USD':
      return '\$';
    case 'GBP':
      return '£';
    case 'CHF':
      return 'CHF';
    case 'EUR':
    default:
      return '€';
  }
}

String formatMoney(int cents, String currency) {
  final sym = currencySymbol(currency);
  final amount = (cents / 100.0).toStringAsFixed(2).replaceAll('.', ',');
  return '$amount $sym';
}

String formatDate(DateTime dt) {
  final d = dt.day.toString().padLeft(2, '0');
  final m = dt.month.toString().padLeft(2, '0');
  final y = dt.year.toString();
  return '$d/$m/$y';
}

/// Normalise une chaîne (minuscules + sans accents) pour la recherche et le tri.
String fold(String input) {
  const map = {
    'à': 'a', 'â': 'a', 'ä': 'a', 'á': 'a', 'ã': 'a', 'å': 'a',
    'ç': 'c',
    'é': 'e', 'è': 'e', 'ê': 'e', 'ë': 'e',
    'î': 'i', 'ï': 'i', 'í': 'i', 'ì': 'i',
    'ô': 'o', 'ö': 'o', 'ó': 'o', 'ò': 'o', 'õ': 'o',
    'ù': 'u', 'û': 'u', 'ü': 'u', 'ú': 'u',
    'ÿ': 'y', 'ý': 'y',
    'ñ': 'n',
  };
  final lower = input.toLowerCase();
  final buf = StringBuffer();
  for (var i = 0; i < lower.length; i++) {
    final ch = lower[i];
    buf.write(map[ch] ?? ch);
  }
  return buf.toString();
}

ImageProvider? itemImageProvider(CatalogItem item) {
  final local = item.localImagePath?.trim() ?? '';
  if (local.isNotEmpty) {
    final f = File(local);
    if (f.existsSync()) return FileImage(f);
  }
  final asset = item.assetImagePath.trim();
  if (asset.isNotEmpty) {
    return AssetImage(asset);
  }
  return null;
}

Widget buildItemThumb(CatalogItem item, {double size = 64}) {
  final provider = itemImageProvider(item);
  if (provider != null) {
    return Image(
      image: provider,
      width: size,
      height: size,
      fit: BoxFit.cover,
      errorBuilder: (_, __, ___) => _fallbackCoinIcon(item, size),
    );
  }
  return _fallbackCoinIcon(item, size);
}

Widget _fallbackCoinIcon(CatalogItem item, double size) {
  return Container(
    width: size,
    height: size,
    color: const Color(0xFFFEF3C7),
    alignment: Alignment.center,
    child: Text(
      '${item.year % 100}'.padLeft(2, '0'),
      style: const TextStyle(
        fontWeight: FontWeight.bold,
        fontSize: 16,
        color: Color(0xFF78350F),
      ),
    ),
  );
}
