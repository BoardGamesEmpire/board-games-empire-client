import 'package:flutter_test/flutter_test.dart';
import 'package:l10n_test_support/l10n_test_support.dart';

/// The #33 key-coverage check for the collection feature's ARB files, with
/// the policy every other feature package uses (see l10n_test_support's
/// README): template descriptions and locale declarations are hard
/// failures, unknown keys are hard failures, partial coverage is allowed and
/// reported.
void main() {
  group('game_collection ARB coverage', () {
    late ArbCoverageReport report;

    setUpAll(() {
      report = analyzeArbDirectory('lib/l10n', templateFileName: 'intl_en.arb');
    });

    test('the template defines the refresh-retry key surface', () {
      // All three are accessible names. The retry button keeps its label
      // while disabled rather than becoming a bare spinner, and the
      // in-progress copy is what the banner announces. The app bar's refresh
      // button names the same pass at rest (#717), and takes the in-progress
      // copy while it runs.
      expect(
        report.templateKeys,
        containsAll(<String>[
          'collectionRefreshRetry',
          'collectionRefreshInProgress',
          'collectionRefreshAction',
        ]),
      );
    });

    test('the template defines the row key surface (#44)', () {
      // One medium key per GameMedium: the row's switch is exhaustive, and
      // these are the other half of that pairing.
      expect(
        report.templateKeys,
        containsAll(<String>[
          'collectionListTitleWithSubtitle',
          'collectionListDetailSeparator',
          'collectionListDetailSpokenSeparator',
          'collectionListMediumPhysical',
          'collectionListMediumDigital',
          'collectionListQuantity',
          'collectionListRating',
          'collectionListRatingSpoken',
          'collectionListLastPlayed',
          'collectionListFavorite',
        ]),
      );
    });

    test('the template defines a key per copy condition (#1134)', () {
      // One per GameCondition: the label's switch is exhaustive, and these
      // are the other half of that pairing.
      expect(
        report.templateKeys,
        containsAll(<String>[
          'collectionConditionBrandNew',
          'collectionConditionLikeNew',
          'collectionConditionVeryGood',
          'collectionConditionGood',
          'collectionConditionAcceptable',
          'collectionConditionPoor',
        ]),
      );
    });

    test('the template defines a key per removal reason (#1134)', () {
      // One per GameRemovalReason, as for the conditions.
      expect(
        report.templateKeys,
        containsAll(<String>[
          'removalReasonSold',
          'removalReasonTraded',
          'removalReasonGifted',
          'removalReasonLost',
          'removalReasonStolen',
          'removalReasonDestroyed',
          'removalReasonOther',
        ]),
      );
    });

    test('the template defines the search, filter and sort key surface '
        '(#715)', () {
      // One sort key per CollectionSort: the menu's switch is exhaustive,
      // and these are the other half of that pairing.
      expect(
        report.templateKeys,
        containsAll(<String>[
          'collectionSearchLabel',
          'collectionSearchClear',
          'collectionSortButton',
          'collectionSortTitle',
          'collectionSortRecentlyAdded',
          'collectionSortPlayTime',
          'collectionSortMinPlayers',
          'collectionSortMaxPlayers',
          'collectionSortRating',
          'collectionResultCount',
          'collectionNoMatchesTitle',
          'collectionNoMatchesBody',
          'collectionClearFilters',
        ]),
      );
    });

    test('every template key carries a translator description', () {
      expect(report.keysMissingDescription, isEmpty, reason: report.describe());
    });

    test('no non-template locale carries keys the template lacks', () {
      for (final locale in report.locales) {
        expect(locale.unknownKeys, isEmpty, reason: report.describe());
      }
    });

    test('declared @@locale values agree with their file names', () {
      for (final locale in report.locales) {
        expect(
          locale.declaredLocaleMatchesFileName,
          isTrue,
          reason: '${locale.fileName} declares ${locale.declaredLocale}',
        );
      }
    });

    test('partial coverage is surfaced, not failed (repo policy)', () {
      if (report.hasUntranslated) {
        // The coverage report is the test's output: partial coverage is
        // surfaced, not failed.
        // ignore: avoid_print
        print(report.describe());
      }
    });
  });
}
