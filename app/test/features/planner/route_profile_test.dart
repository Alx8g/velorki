import 'package:flutter_test/flutter_test.dart';
import 'package:velorki/features/planner/domain/route_profile.dart';

void main() {
  test('upstream profile names resolve to their profiles', () {
    for (final profile in RouteProfile.values) {
      expect(RouteProfile.fromName(profile.brouterName), profile);
    }
  });

  test('engine profile names resolve to their profiles', () {
    for (final profile in RouteProfile.values) {
      expect(RouteProfile.fromName(profile.engineName), profile);
    }
  });

  test('an unknown profile name falls back', () {
    expect(
      RouteProfile.fromName('unicycle', fallback: RouteProfile.gravel),
      RouteProfile.gravel,
    );
  });
}
