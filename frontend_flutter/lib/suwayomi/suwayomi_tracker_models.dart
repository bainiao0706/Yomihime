class SuwayomiTracker {
  const SuwayomiTracker({
    required this.id,
    required this.name,
    required this.icon,
    required this.isLoggedIn,
    this.authUrl,
    this.supportsTrackDeletion = false,
    this.supportsReadingDates = false,
    this.supportsPrivateTracking = false,
    this.statuses = const [],
    this.scores = const [],
  });

  factory SuwayomiTracker.fromJson(Map<String, dynamic> json) {
    return SuwayomiTracker(
      id: json['id'] as int,
      name: json['name'] as String,
      icon: json['icon'] as String,
      isLoggedIn: json['isLoggedIn'] as bool,
      authUrl: json['authUrl'] as String?,
      supportsTrackDeletion: json['supportsTrackDeletion'] as bool? ?? false,
      supportsReadingDates: json['supportsReadingDates'] as bool? ?? false,
      supportsPrivateTracking:
          json['supportsPrivateTracking'] as bool? ?? false,
      statuses: List.unmodifiable(
        (json['statuses'] as List? ?? const [])
            .cast<Map<String, dynamic>>()
            .map(SuwayomiTrackerStatus.fromJson),
      ),
      scores: List.unmodifiable(
        (json['scores'] as List? ?? const []).cast<String>(),
      ),
    );
  }

  final int id;
  final String name;
  final String icon;
  final bool isLoggedIn;
  final String? authUrl;
  final bool supportsTrackDeletion;
  final bool supportsReadingDates;
  final bool supportsPrivateTracking;
  final List<SuwayomiTrackerStatus> statuses;
  final List<String> scores;
}

class SuwayomiTrackerStatus {
  const SuwayomiTrackerStatus({required this.value, required this.name});

  factory SuwayomiTrackerStatus.fromJson(Map<String, dynamic> json) {
    return SuwayomiTrackerStatus(
      value: json['value'] as int,
      name: json['name'] as String,
    );
  }

  final int value;
  final String name;

  String get label => switch (name.toLowerCase()) {
        'reading' || 'reading list' => '正在阅读',
        'completed' || 'complete list' => '已读完',
        'on hold' || 'on hold list' || 'paused' => '搁置',
        'dropped' => '已弃读',
        'unfinished list' => '未读完',
        'plan to read' || 'wish list' => '计划阅读',
        'rereading' => '重读中',
        'considering' => '考虑阅读',
        _ => name,
      };
}

class SuwayomiTrackSearch {
  const SuwayomiTrackSearch({
    required this.id,
    required this.trackerId,
    required this.remoteId,
    required this.title,
    required this.coverUrl,
    required this.trackingUrl,
    required this.totalChapters,
    this.summary = '',
  });

  factory SuwayomiTrackSearch.fromJson(Map<String, dynamic> json) {
    return SuwayomiTrackSearch(
      id: json['id'] as int,
      trackerId: json['trackerId'] as int,
      remoteId: json['remoteId'] as String,
      title: json['title'] as String,
      coverUrl: json['coverUrl'] as String,
      trackingUrl: json['trackingUrl'] as String,
      totalChapters: json['totalChapters'] as int,
      summary: json['summary'] as String,
    );
  }

  final int id;
  final int trackerId;

  /// Keep the GraphQL LongString intact when passing it to bindTrack.
  final String remoteId;
  final String title;
  final String coverUrl;
  final String trackingUrl;
  final int totalChapters;
  final String summary;
}

class SuwayomiTrackRecord {
  const SuwayomiTrackRecord({
    required this.id,
    required this.mangaId,
    required this.trackerId,
    required this.remoteId,
    this.libraryId,
    required this.title,
    required this.lastChapterRead,
    required this.totalChapters,
    required this.status,
    required this.score,
    required this.displayScore,
    required this.remoteUrl,
    required this.startDate,
    required this.finishDate,
    required this.isPrivate,
  });

  factory SuwayomiTrackRecord.fromJson(Map<String, dynamic> json) {
    return SuwayomiTrackRecord(
      id: json['id'] as int,
      mangaId: json['mangaId'] as int,
      trackerId: json['trackerId'] as int,
      remoteId: json['remoteId'] as String,
      libraryId: json['libraryId'] as String?,
      title: json['title'] as String,
      lastChapterRead: (json['lastChapterRead'] as num).toDouble(),
      totalChapters: json['totalChapters'] as int,
      status: json['status'] as int,
      score: (json['score'] as num).toDouble(),
      displayScore: json['displayScore'] as String,
      remoteUrl: json['remoteUrl'] as String,
      startDate: json['startDate'] as String,
      finishDate: json['finishDate'] as String,
      isPrivate: json['private'] as bool,
    );
  }

  final int id;
  final int mangaId;
  final int trackerId;
  final String remoteId;
  final String? libraryId;
  final String title;
  final double lastChapterRead;
  final int totalChapters;
  final int status;
  final double score;
  final String displayScore;
  final String remoteUrl;
  final String startDate;
  final String finishDate;
  final bool isPrivate;
}
