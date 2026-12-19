import 'package:hive/hive.dart';
import 'package:ferrous/core/models/book.dart';

class BookAdapter extends TypeAdapter<Book> {
  @override
  final int typeId = 0;

  @override
  Book read(BinaryReader reader) {
    final numOfFields = reader.readByte();
    final fields = <int, dynamic>{
      for (int i = 0; i < numOfFields; i++) reader.readByte(): reader.read(),
    };
    final currentPage = fields[5] as int;
    final lastOpened = fields[7] as DateTime?;
    final addedAt = fields[8] as DateTime?;
    final sectionIndex = fields[9] as int? ?? 0;
    final scrollPosition = fields[10] as double? ?? 0.0;
    final lastReadingSentenceStart = fields[15] as int? ?? -1;
    final lastTtsSentenceStart = fields[17] as int? ?? -1;

    final bool hasBeenOpened;
    if (fields[23] is bool) {
      hasBeenOpened = fields[23] as bool;
    } else {
      // Backwards-compatible migration for legacy Hive records without field 23.
      final hasProgress = currentPage > 0 ||
          sectionIndex > 0 ||
          scrollPosition > 0.0 ||
          lastReadingSentenceStart > 0 ||
          lastTtsSentenceStart > 0;
      final timestampDiverged = lastOpened != null &&
          addedAt != null &&
          lastOpened.difference(addedAt).abs() > const Duration(seconds: 2);
      hasBeenOpened = hasProgress || timestampDiverged;
    }

    return Book(
      id: fields[0] as String,
      title: fields[1] as String,
      author: fields[2] as String,
      filePath: fields[3] as String? ?? '',
      format: fields[4] as String,
      currentPage: currentPage,
      totalPages: fields[6] as int,
      lastOpened: lastOpened,
      addedAt: addedAt,
      sectionIndex: sectionIndex,
      scrollPosition: scrollPosition,
      coverPath: fields[11] as String?,
      sourceType: parseBookSourceType(fields[12] as String?),
      sourceUri: fields[13] as String?,
      readingMode: parseReadingMode(fields[14] as String?),
      lastReadingSentenceStart: lastReadingSentenceStart,
      lastReadingSentenceEnd: fields[16] as int? ?? -1,
      lastTtsSentenceStart: lastTtsSentenceStart,
      lastTtsSentenceEnd: fields[18] as int? ?? -1,
      lastTtsPage: fields[19] as int? ?? 0,
      lastTtsSection: fields[20] as int? ?? 0,
      fileSize: fields[21] as int?,
      fileLastModified: fields[22] as DateTime?,
      hasBeenOpened: hasBeenOpened,
    );
  }

  @override
  void write(BinaryWriter writer, Book obj) {
    writer
      ..writeByte(24)
      ..writeByte(0)
      ..write(obj.id)
      ..writeByte(1)
      ..write(obj.title)
      ..writeByte(2)
      ..write(obj.author)
      ..writeByte(3)
      ..write(obj.filePath)
      ..writeByte(4)
      ..write(obj.format)
      ..writeByte(5)
      ..write(obj.currentPage)
      ..writeByte(6)
      ..write(obj.totalPages)
      ..writeByte(7)
      ..write(obj.lastOpened)
      ..writeByte(8)
      ..write(obj.addedAt)
      ..writeByte(9)
      ..write(obj.sectionIndex)
      ..writeByte(10)
      ..write(obj.scrollPosition)
      ..writeByte(11)
      ..write(obj.coverPath)
      ..writeByte(12)
      ..write(obj.sourceType.name)
      ..writeByte(13)
      ..write(obj.sourceUri)
      ..writeByte(14)
      ..write(obj.readingMode.name)
      ..writeByte(15)
      ..write(obj.lastReadingSentenceStart)
      ..writeByte(16)
      ..write(obj.lastReadingSentenceEnd)
      ..writeByte(17)
      ..write(obj.lastTtsSentenceStart)
      ..writeByte(18)
      ..write(obj.lastTtsSentenceEnd)
      ..writeByte(19)
      ..write(obj.lastTtsPage)
      ..writeByte(20)
      ..write(obj.lastTtsSection)
      ..writeByte(21)
      ..write(obj.fileSize)
      ..writeByte(22)
      ..write(obj.fileLastModified)
      ..writeByte(23)
      ..write(obj.hasBeenOpened);
  }

  @override
  int get hashCode => typeId.hashCode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BookAdapter &&
          runtimeType == other.runtimeType &&
          typeId == other.typeId;
}
