"""client_info: where a request comes from (an app-naming session header, the User-Agent, the body's user field)
and the task it asks (the newest user message's text, a Responses input, a raw prompt)."""
import unittest

from serve.client_info import TASK_CHARS, app_of, client_info, task_hint


class Headers:
    """A header mapping with the case-insensitive get BaseHTTPRequestHandler's provides."""

    def __init__(self, **kw):
        self._h = {k.lower(): v for k, v in kw.items()}

    def get(self, name, default=None):
        return self._h.get(name.lower(), default)


class AppLabel(unittest.TestCase):
    def test_a_session_header_that_names_the_app_wins(self):
        h = Headers(**{"User-Agent": "claude-cli/1.2.3", "x-opencode-session-id": "sess-42"})
        self.assertEqual(app_of(h), "opencode")
        self.assertEqual(app_of(Headers(**{"x-claude-code-session-id": "c1"})), "claude-code")
        self.assertEqual(app_of(Headers(**{"x-grok-conv-id": "g1"})), "grok")

    def test_the_user_agent_product_names_the_app(self):
        self.assertEqual(app_of(Headers(**{"User-Agent": "opencode/1.2.3"})), "opencode")
        self.assertEqual(app_of(Headers(**{"User-Agent": "python-requests/2.32.3"})), "python-requests")
        self.assertEqual(app_of(Headers(**{"User-Agent": "MyAgent (built 2026)"})), "MyAgent")

    def test_no_header_names_no_app(self):
        self.assertIsNone(app_of(Headers()))
        self.assertIsNone(app_of(Headers(**{"User-Agent": "   "})))


class TaskHint(unittest.TestCase):
    def test_the_newest_user_message_is_the_task(self):
        req = {"messages": [{"role": "system", "content": "You are a coder."},
                            {"role": "user", "content": "first ask"},
                            {"role": "assistant", "content": "sure"},
                            {"role": "user", "content": "now fix the parser"}]}
        self.assertEqual(task_hint(req), "now fix the parser")

    def test_only_text_blocks_of_a_user_message_carry_the_task(self):
        req = {"messages": [{"role": "user", "content": [
            {"type": "tool_result", "tool_use_id": "t", "content": "output"},
            {"type": "image", "source": {}},
            {"type": "text", "text": "now run the tests"}]}]}
        self.assertEqual(task_hint(req), "now run the tests")

    def test_an_empty_user_turn_falls_back_to_an_older_one(self):
        req = {"messages": [{"role": "user", "content": "the real task"},
                            {"role": "tool", "content": "result"},
                            {"role": "user", "content": [{"type": "tool_result", "content": "x"}]}]}
        self.assertEqual(task_hint(req), "the real task")

    def test_the_anthropic_shape(self):
        req = {"messages": [{"role": "user", "content": [{"type": "text", "text": "审查这段代码"}]}],
               "system": "You are helpful."}
        self.assertEqual(task_hint(req), "审查这段代码")

    def test_the_responses_shape(self):
        self.assertEqual(task_hint({"input": "summarise this"}), "summarise this")
        self.assertEqual(task_hint({"input": [{"role": "user", "content": [{"type": "input_text", "text": "t"},
                                                                          {"type": "text", "text": "the task"}]}]}),
                         "the task")

    def test_a_raw_prompt(self):
        self.assertEqual(task_hint({"prompt": "Once upon a time"}), "Once upon a time")

    def test_no_text_names_no_task(self):
        self.assertIsNone(task_hint({"messages": []}))
        self.assertIsNone(task_hint({"prompt": [1, 2, 3]}))          # a token list carries no readable text
        self.assertIsNone(task_hint(None))
        self.assertIsNone(task_hint({}))

    def test_a_long_task_is_one_bounded_line(self):
        req = {"messages": [{"role": "user", "content": "word " * 200}]}
        self.assertEqual(len(task_hint(req)), TASK_CHARS)


class ClientInfo(unittest.TestCase):
    def test_the_caller_falls_back_to_the_bodys_own_user_field(self):
        info = client_info(Headers(), {"user": "eval-runner", "messages": [{"role": "user", "content": "go"}]})
        self.assertEqual(info, {"app": "eval-runner", "task": "go"})

    def test_the_anthropic_metadata_names_the_caller(self):
        info = client_info(Headers(), {"metadata": {"user_id": "acct-9"}, "messages": []})
        self.assertEqual(info, {"app": "acct-9"})

    def test_everything_together(self):
        info = client_info(Headers(**{"User-Agent": "claude-cli/1.2.3", "x-grok-session-id": "g9"}),
                           {"messages": [{"role": "user", "content": "fix  the\nparser"}]}, session="conv 42")
        self.assertEqual(info, {"app": "grok", "session": "conv 42", "task": "fix the parser"})

    def test_a_request_that_names_nothing_says_nothing(self):
        self.assertEqual(client_info(Headers(), {"messages": []}), {})
        self.assertEqual(client_info(None, None, None), {})


if __name__ == "__main__":
    unittest.main()