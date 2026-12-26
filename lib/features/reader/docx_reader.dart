import 'package:flutter/material.dart';
import 'package:ferrous/features/reader/html_reader_screen.dart';
import 'package:ferrous/src/rust/api/docx.dart';

class DocxReaderScreen extends HtmlReaderScreen {
  const DocxReaderScreen({
    super.key,
    required super.book,
    required super.repository,
  });

  @override
  State<DocxReaderScreen> createState() => _DocxReaderScreenState();
}

class _DocxReaderScreenState extends HtmlReaderScreenState<DocxReaderScreen> {
  @override
  HtmlReaderConfig get config => HtmlReaderConfig.docx;

  @override
  Future<String> loadContent(String path, {String? mediaDir}) async {
    return await readDocxToHtml(path: path, mediaDir: mediaDir);
  }
}
