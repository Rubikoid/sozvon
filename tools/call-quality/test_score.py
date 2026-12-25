import unittest

from score import score


def turn(case, track, speaker, start, end, text):
    return dict(case=case, track=track, speaker=speaker, start=start, end=end, text=text)


class AttributionScoreTest(unittest.TestCase):
    def setUp(self):
        self.refs = [
            turn("anchor", "system", "a", 1, 2, "Проверил отчёт"),
            turn("anchor", "system", "b", 3, 4, "Письмо готово"),
            turn("remote_handoff", "system", "a", 5, 6, "Я закончил"),
            turn("remote_handoff", "system", "b", 6.06, 6.4, "Да"),
            turn("real_reply", "mic", "me", 8, 9, "Да, да"),
            turn("echo", "system", "b", 10, 11, "Да, да"),
        ]
        self.echo = turn("echo", "mic", "me", 10.15, 11.15, "Да, да")
        self.reference = {"expected_utterances": self.refs, "non_utterances": [self.echo]}
        self.rows = [dict(r, speaker={"a": "1", "b": "2", "me": "Я"}[r["speaker"]]) for r in self.refs]

    def test_labels_are_unordered_but_wrong_speaker_is_an_error(self):
        reverse = {"1": "2", "2": "1", "Я": "Я"}
        relabeled = [dict(r, speaker=reverse[r["speaker"]]) for r in self.rows]
        self.assertEqual(score(self.reference, relabeled)["cases"], score(self.reference, self.rows)["cases"])
        relabeled[3]["speaker"] = relabeled[2]["speaker"]
        handoff = score(self.reference, relabeled)["cases"]["remote_handoff"]
        self.assertEqual((handoff["short_replies_survived"], handoff["short_replies_correct"], handoff["wrong"]), (1, 0, 1))
        relabeled[3]["speaker"] = "unmapped"
        handoff = score(self.reference, relabeled)["cases"]["remote_handoff"]
        self.assertEqual((handoff["short_replies_survived"], handoff["short_replies_correct"], handoff["unscorable"]), (1, 0, 1))
        relabeled[3]["speaker"] = None
        self.assertEqual(score(self.reference, relabeled)["cases"]["remote_handoff"]["unresolved"], 1)

    def test_duplicate_insertions_and_suppressed_or_unexplained_reply(self):
        rows = self.rows[:4] + self.rows[5:] + [dict(self.echo, speaker="Я"),
                                               turn("none", "system", "1", 14, 15, "Лишнее")]
        rows.append(dict(self.rows[3]))
        result = score(self.reference, rows)["cases"]
        self.assertEqual(result["echo"]["echo_confirmed_words"], 2)
        self.assertEqual(result["outside_intervals"]["insertions"], 3)
        self.assertEqual(result["remote_handoff"]["insertions"], 1)
        self.assertEqual(result["real_reply"]["missing"], 2)
        self.assertEqual(result["real_reply"]["missing_reply_without_proven_echo"], 1)
        proved = score(self.reference, rows, dropped=[self.rows[4]])["cases"]
        self.assertEqual(proved["real_reply"]["independently_spoken_removed_as_echo"], 1)
        self.assertEqual(proved["real_reply"]["missing_reply_without_proven_echo"], 0)

    def test_one_ambiguous_token_cannot_make_either_reply_survive(self):
        references = {"expected_utterances": [
            *self.refs[:2], turn("remote_handoff", "system", "a", 5, 5.3, "Да"),
            turn("remote_handoff", "system", "b", 5.2, 5.5, "Да"),
        ]}
        output = self.rows[:2] + [turn("none", "system", "1", 5.2, 5.3, "Да")]
        result = score(references, output)
        handoff = result["cases"]["remote_handoff"]
        self.assertEqual((handoff["short_replies"], handoff["short_replies_survived"], handoff["unscorable"]), (2, 0, 2))
        self.assertEqual(len(result["ambiguous_output_tokens"]), 1)

    def test_word_level_suppression_matches_only_missing_mic_occurrences(self):
        reply = turn("real_reply", "mic", "me", 8, 9, "Да да верно")
        reference = {"expected_utterances": [reply]}
        words = [turn("real_reply", "mic", "me", 8 + i / 4, 8 + (i + 1) / 4, text)
                 for i, text in enumerate(("Да", "да", "верно"))]

        def outcome(kept, removed):
            case = score(reference, kept, dropped=removed)["cases"]["real_reply"]
            return case["missing"], case["independently_spoken_removed_as_echo"], case["missing_reply_without_proven_echo"]

        self.assertEqual(outcome(words[:1], words[1:]), (2, 1, 0))
        self.assertEqual(outcome(words[:2], [words[1]]), (1, 0, 1))
        self.assertEqual(outcome(words, [words[1]]), (0, 0, 0))
        self.assertEqual(outcome(words[:1], [dict(words[1], track="system")]), (2, 0, 1))
        self.assertEqual(outcome(words[:1], [dict(words[1], start=8.0, end=8.0)]), (2, 1, 0))


if __name__ == "__main__":
    unittest.main()
