import 'package:flutter/foundation.dart';

import '../../../core/geo/ride_stats.dart';
import 'gps_precision.dart';
import 'recording_snapshot.dart';
import 'ride.dart';

/// What `recording_state.json` says: which ride is being recorded and how.
@immutable
class RecordingState {
  /// Creates a state.
  const RecordingState({
    required this.rideId,
    required this.startedAt,
    required this.status,
    this.routeId,
    this.pauses = const <RidePause>[],
    this.precision = GpsPrecision.normal,
    this.serviceGeneration,
  });

  /// Reads a state back from [toJson]; returns `null` when the map is not one.
  static RecordingState? fromJson(Map<String, Object?> json) {
    final rideId = json['rideId'];
    final startedAt = DateTime.tryParse(json['startedAt'] as String? ?? '');
    if (rideId is! String || rideId.isEmpty || startedAt == null) return null;
    final pauses = json['pauses'];
    return RecordingState(
      rideId: rideId,
      startedAt: startedAt.toUtc(),
      status: RecordingStatus.fromName(json['status'] as String?),
      routeId: json['routeId'] as String?,
      precision: GpsPrecision.fromName(json['precision'] as String?),
      serviceGeneration: json['serviceGeneration'] as String?,
      pauses: pauses is List
          ? <RidePause>[
              for (final entry in pauses)
                if (entry is Map<String, Object?>) RidePause.fromJson(entry),
            ]
          : const <RidePause>[],
    );
  }

  /// Id of the ride being recorded; also the journal's file name.
  final String rideId;

  /// When the recording started.
  final DateTime startedAt;

  /// Whether the recorder is active or paused.
  final RecordingStatus status;

  /// The saved route being followed, if any.
  final String? routeId;

  /// Every pause so far, the last one still open while paused.
  ///
  /// A recording that continues an already saved ride starts with that ride's
  /// pauses plus one [RidePause.seam]: the stretch between the moment the ride
  /// was finished and the moment it was picked up again. A restarted recorder
  /// adds the same kind of seam for the time it provably spent dead.
  final List<RidePause> pauses;

  /// Whether this recording picks up an earlier stretch of the ride across a
  /// seam, deliberately after a finish or after a crash.
  bool get isContinuation => pauses.any((pause) => pause.seam);

  /// How hard the GPS is driven for this ride.
  ///
  /// Written down with the rest because the recorder that reads it may be the
  /// foreground service isolate, which has no access to the preferences the
  /// rider set the profile in: the state file is how the choice crosses over.
  final GpsPrecision precision;

  /// The generation of the foreground service recording this ride, when one
  /// started it. The main isolate mints one per service start and the service
  /// echoes it in its terminal message, so a late acknowledgement can never be
  /// taken for the next generation of the same ride.
  final String? serviceGeneration;

  /// The breaks among the pauses, for the statistics: a segment across one
  /// counts neither distance nor moving time.
  List<StatsBreak> get statsBreaks => statsBreaksOf(pauses);

  /// This state with the recorder-dead stretch before a restart marked as a
  /// seam.
  ///
  /// The stretch starts at [lastEvidenceAt], the timestamp of the newest fix
  /// the journal proves the old recorder saw, and ends at [restartedAt], when
  /// the replacement recorder begins. Nothing inside it can have been
  /// journalled, so even a sub-thirty-second restart is an explicit statistics
  /// break rather than a straight line the rider never rode.
  ///
  /// An existing seam over the boundary is enough: the seam "Continue this
  /// ride" already wrote is one. A pause is not, even a manual one that makes
  /// the same segment a statistics break — it says when the rider paused, not
  /// when the recorder died. The seam is inserted before an open pause,
  /// keeping the invariant that the pause the recorder is sitting in is the
  /// last one.
  RecordingState withInterruptionSeam({
    required DateTime? lastEvidenceAt,
    required DateTime restartedAt,
  }) {
    final evidence = lastEvidenceAt?.toUtc();
    if (evidence == null) return this;
    var end = restartedAt.toUtc();
    if (end.isBefore(evidence)) return this;
    if (!end.isAfter(evidence)) {
      // A break of zero width would not overlap the segment it has to cut;
      // one microsecond is the smallest positive boundary after the last fix.
      end = evidence.add(const Duration(microseconds: 1));
    }

    final covered = pauses.any((pause) {
      if (!pause.seam) return false;
      final gap = pause.asStatsBreak;
      return gap != null &&
          gap.startedAt.isBefore(end) &&
          gap.endedAt.isAfter(evidence);
    });
    if (covered) return this;

    final open = pauses.isNotEmpty && pauses.last.endedAt == null
        ? pauses.last
        : null;
    final seam = RidePause.seam(startedAt: evidence, endedAt: end);
    if (open == null) {
      return copyWith(pauses: <RidePause>[...pauses, seam]);
    }
    return copyWith(
      pauses: <RidePause>[...pauses.take(pauses.length - 1), seam, open],
    );
  }

  /// A copy with the given fields replaced.
  RecordingState copyWith({
    RecordingStatus? status,
    List<RidePause>? pauses,
    GpsPrecision? precision,
    String? serviceGeneration,
  }) => RecordingState(
    rideId: rideId,
    startedAt: startedAt,
    status: status ?? this.status,
    routeId: routeId,
    pauses: pauses ?? this.pauses,
    precision: precision ?? this.precision,
    serviceGeneration: serviceGeneration ?? this.serviceGeneration,
  );

  /// This state as JSON.
  Map<String, Object?> toJson() => <String, Object?>{
    'rideId': rideId,
    'startedAt': startedAt.toUtc().toIso8601String(),
    'status': status.name,
    if (routeId != null) 'routeId': routeId,
    'pauses': pauses.map((p) => p.toJson()).toList(),
    'precision': precision.name,
    if (serviceGeneration != null) 'serviceGeneration': serviceGeneration,
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RecordingState &&
          other.rideId == rideId &&
          other.startedAt == startedAt &&
          other.status == status &&
          other.routeId == routeId &&
          other.precision == precision &&
          other.serviceGeneration == serviceGeneration &&
          listEquals(other.pauses, pauses);

  @override
  int get hashCode => Object.hash(
    rideId,
    startedAt,
    status,
    routeId,
    precision,
    serviceGeneration,
    Object.hashAll(pauses),
  );

  @override
  String toString() =>
      'RecordingState($rideId, ${status.name}, started $startedAt)';
}
