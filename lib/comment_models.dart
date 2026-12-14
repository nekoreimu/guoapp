import 'models.dart';

class DramaComment {
  DramaComment.fromJson(Map json)
    : id = json['id'] as String? ?? '',
      author = json['author'] as String? ?? '',
      replyTo = json['replyTo'] as String? ?? '',
      text = json['text'] as String? ?? '',
      score = json['score'] as String? ?? '',
      likes = intValue(json['likes']),
      replies = intValue(json['replies']),
      timestamp = intValue(json['timestamp']);

  final String id, author, replyTo, text, score;
  final int likes, replies, timestamp;
}

class CommentPage {
  CommentPage.fromJson(Map<String, dynamic> json)
    : items = [
        for (final row in (json['items'] as List? ?? const []).whereType<Map>())
          DramaComment.fromJson(row),
      ],
      total = intValue(json['total']),
      cursor = json['cursor'] as String? ?? '';

  final List<DramaComment> items;
  final int total;
  final String cursor;
}
