"""v10 section fetcher: v9's window choice and cut checks (as loaded by v10), and v10's admission, bot-check, free-space
and header-check rules. No network, no media. Run: python3 -I -B dataset/acquisition/youtube-v10/test_fetch_sections.py"""
import importlib.util
import os
import sys
import unittest

sys.dont_write_bytecode = True


def _load(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


fs = _load(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'fetch_sections.py'), 'fetch_sections_v10')
v9 = fs.v9


class LoadedV9Tests(unittest.TestCase):
    def test_v9_is_redirected(self):
        self.assertEqual(v9.OUTPUT, 'data_video/youtube-v10-sections')
        self.assertIs(v9._url, fs._url)
        self.assertEqual((v9.FRACTIONS, v9.PRE, v9.POST, v9.WINDOW, v9.MAX_GAP), ((0.2, 0.4, 0.7), 6, 12, 10, 1.5))


class ChooseTests(unittest.TestCase):   # v9's, unchanged
    def test_smallest_gap_wins_then_the_latest(self):
        self.assertEqual(v9.choose([30.0, 32.0, 34.0, 36.5], [30.0, 32.1, 34.9], target=35.0), (30.0, 30.0))
        self.assertEqual(v9.choose([30.0, 32.0], [30.1, 32.1], target=35.0), (32.0, 32.1))

    def test_lookback_is_six_seconds(self):
        self.assertIsNone(v9.choose([28.0, 40.0], [28.0, 40.0], target=35.0))
        self.assertEqual(v9.choose([29.0, 40.0], [29.0, 40.0], target=35.0), (29.0, 29.0))

    def test_gap_above_limit_skips(self):
        self.assertIsNone(v9.choose([33.0], [30.0, 35.0], target=35.0))

    def test_no_sdr_keyframes_skips(self):
        self.assertIsNone(v9.choose([33.0], [], target=35.0))


class CheckTests(unittest.TestCase):   # v9's, unchanged
    def test_section_must_cover_the_whole_window(self):
        self.assertTrue(v9.covers(last_pts=45.98, start=36.0))
        self.assertFalse(v9.covers(last_pts=44.0, start=36.0))

    def test_window_must_start_on_the_chosen_keyframe(self):
        self.assertTrue(v9.starts_on(first_pts=36.0004, start=36.0))
        self.assertFalse(v9.starts_on(first_pts=34.0, start=36.0))


def _candidate(i, role='recommended', sdr='315'):
    return {'id': f'id{i:09d}', 'role': role, 'channel': 'c', 'title': 't', 'uploadDate': '20260101',
            'durationSeconds': 200, 'hdr': {'formatId': '337', 'resolution': '3840x2160'},
            'sdr': {'formatId': sdr, 'resolution': '3840x2160'}}


class AdmissionTests(unittest.TestCase):
    def setUp(self):
        self.entries = fs.recommended({'candidates': [_candidate(i) for i in range(18)]
                                       + [_candidate(99, role='spares')]})

    def test_only_recommended_become_entries(self):
        self.assertEqual(len(self.entries), 18)
        self.assertNotIn('id000000099', [e['id'] for e in self.entries])
        self.assertEqual(self.entries[0]['sdr_fmt'], '315')

    def test_all_eighteen_by_default_or_a_requested_subset(self):
        self.assertEqual(len(fs.admit(self.entries, [], set())), 18)
        self.assertEqual([e['id'] for e in fs.admit(self.entries, ['id000000003'], set())], ['id000000003'])

    def test_spares_and_other_ids_are_refused(self):
        for wanted in (['id000000099'], ['dQw4w9WgXcQ']):
            with self.assertRaises(SystemExit):
                fs.admit(self.entries, wanted, set())

    def test_sealed_or_spent_uploads_are_refused(self):
        with self.assertRaises(SystemExit):
            fs.admit(self.entries, [], {'id000000005'})
        sealed = [dict(self.entries[0], id='rTyxh15BCsw')] + self.entries[1:]
        with self.assertRaises(SystemExit):
            fs.admit(sealed, [], set())

    def test_wrong_count_is_refused(self):
        with self.assertRaises(SystemExit):
            fs.admit(self.entries[:17], [], set())

    def test_hdr_format_must_be_337(self):
        bad = _candidate(1)
        bad['hdr']['formatId'] = '401'
        with self.assertRaises(AssertionError):
            fs.recommended({'candidates': [bad]})


class GuardTests(unittest.TestCase):
    def test_bot_check_is_recognised(self):
        self.assertTrue(fs.bot_checked("ERROR: [youtube] x: Sign in to confirm you're not a bot."))
        self.assertFalse(fs.bot_checked('ERROR: [youtube] x: Requested format is not available.'))

    def test_bot_check_is_not_a_called_process_error(self):
        self.assertFalse(issubclass(fs.BotCheck, fs.subprocess.CalledProcessError))

    def test_free_space_from_df(self):
        df = ('Filesystem   1024-blocks      Used Available Capacity iused    ifree %iused  Mounted on\n'
              '/dev/disk7s1   249854256 240333492   9385748    97%  520168 93857480    1%   /Volumes/game\n')
        self.assertEqual(fs.free_kb(df), 9385748)
        self.assertGreater(9385748, fs.MIN_FREE_KB)
        self.assertLess(2 * 1024 * 1024, fs.MIN_FREE_KB)


HDR = {'codec_name': 'vp9', 'profile': 'Profile 2', 'pix_fmt': 'yuv420p10le', 'width': 3840, 'height': 2160,
       'color_space': 'bt2020nc', 'color_transfer': 'arib-std-b67', 'color_primaries': 'bt2020',
       'r_frame_rate': '60/1'}
SDR = {'codec_name': 'vp9', 'profile': 'Profile 0', 'pix_fmt': 'yuv420p', 'width': 3840, 'height': 2160,
       'color_space': 'bt709', 'color_transfer': 'bt709', 'color_primaries': 'bt709', 'r_frame_rate': '60/1'}


class HeaderTests(unittest.TestCase):
    def test_hlg_rendition_passes_and_pq_fails(self):
        self.assertTrue(all(fs.stream_checks('hdr', HDR, '3840x2160').values()))
        checks = fs.stream_checks('hdr', dict(HDR, color_transfer='smpte2084'), '3840x2160')
        self.assertFalse(checks['transfer arib-std-b67 (HLG)'])

    def test_hdr_must_be_ten_bit_profile_two_2160p(self):
        self.assertFalse(all(fs.stream_checks('hdr', dict(HDR, pix_fmt='yuv420p'), '3840x2160').values()))
        self.assertFalse(all(fs.stream_checks('hdr', dict(HDR, profile='Profile 0'), '3840x2160').values()))
        self.assertFalse(all(fs.stream_checks('hdr', dict(HDR, height=1440), '3840x2160').values()))

    def test_sdr_must_be_bt709_eight_bit_and_untagged_is_not_a_pass(self):
        self.assertTrue(all(fs.stream_checks('sdr', SDR, '3840x2160').values()))
        self.assertFalse(all(fs.stream_checks('sdr', dict(SDR, pix_fmt='yuv420p10le'), '3840x2160').values()))
        untagged = {k: v for k, v in SDR.items() if k != 'color_primaries'}
        self.assertFalse(fs.stream_checks('sdr', untagged, '3840x2160')['primaries bt709'])

    def test_pair_timing_uses_v9_tolerances(self):
        probe = lambda start, duration, rate='60/1': {'format': {'start_time': start, 'duration': duration},
                                                      'streams': [{'r_frame_rate': rate}]}
        window = {'hdrStartSeconds': 38.839, 'sdrStartSeconds': 38.839}
        self.assertTrue(all(fs.pair_checks(probe('0.000000', '10.000'), probe('0.000000', '9.983'), window).values()))
        self.assertFalse(all(fs.pair_checks(probe('0.016', '10'), probe('0', '10'), window).values()))
        self.assertFalse(all(fs.pair_checks(probe('0', '9.7'), probe('0', '10'), window).values()))
        self.assertFalse(all(fs.pair_checks(probe('0', '10'), probe('0', '10', '30/1'), window).values()))
        late = {'hdrStartSeconds': 38.839, 'sdrStartSeconds': 38.856}
        self.assertFalse(all(fs.pair_checks(probe('0', '10'), probe('0', '10'), late).values()))
        near = {'hdrStartSeconds': 100.367, 'sdrStartSeconds': 100.366}   # v9 had one at -1 ms
        self.assertTrue(all(fs.pair_checks(probe('0', '10'), probe('0', '10'), near).values()))


if __name__ == '__main__':
    unittest.main()
