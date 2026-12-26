import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:ferrous/core/models/word_definition.dart';

class DictionaryRepository {
  static const String _baseUrl = 'https://api.dictionaryapi.dev/api/v2/entries/en';
  static const Duration defaultTimeout = Duration(seconds: 10);

  final http.Client? _client;
  final http.Client Function() _clientFactory;
  final Duration _timeout;

  DictionaryRepository({
    http.Client? client,
    Duration timeout = defaultTimeout,
    @visibleForTesting http.Client Function()? clientFactory,
  })  : _client = client,
        _clientFactory = clientFactory ?? http.Client.new,
        _timeout = timeout;

  /// Fetches definitions for a word.
  Future<List<WordDefinition>> fetchDefinition(String word) async {
    final cleanWord = word.trim().toLowerCase();
    if (cleanWord.isEmpty) {
      throw Exception('Word cannot be empty');
    }
    if (cleanWord == '.' || cleanWord == '..') {
      throw Exception('Invalid word "$cleanWord"');
    }

    final encodedWord = Uri.encodeComponent(cleanWord);
    final uri = Uri.parse('$_baseUrl/$encodedWord');
    if (!uri.path.startsWith('/api/v2/entries/en/') ||
        uri.pathSegments.length != 5) {
      throw Exception('Invalid word "$cleanWord"');
    }

    final ownedClient = _client == null ? _clientFactory() : null;
    final client = _client ?? ownedClient!;
    final http.Response response;
    try {
      response = await client.get(uri).timeout(_timeout);
    } on TimeoutException {
      throw Exception('Dictionary lookup timed out for "$cleanWord"');
    } finally {
      ownedClient?.close();
    }

    if (response.statusCode == 200) {
      final List<dynamic> data = json.decode(response.body);
      return data
          .map((item) => WordDefinition.fromJson(item as Map<String, dynamic>))
          .toList();
    } else if (response.statusCode == 404) {
      throw Exception('No definition found for "$cleanWord"');
    } else {
      throw Exception('Failed to fetch definition: ${response.statusCode}');
    }
  }
}
