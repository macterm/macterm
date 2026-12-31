"""The steps of the pane surface tests (test/app_relay_v2.bats): an app that
answers the server's `pane.surface`, and a client on the session `s1`."""

from v2client import ServerClient, CONTROL


class Steps:
    def __init__(self):
        self.app = ServerClient(level=3)
        self.app.call("app.serve")
        self.cli = ServerClient(level=3)
        self.cli.next_id = 1000
        self.done = set()

    def asked(self):
        """The server's `pane.surface` requests that have no answer yet."""
        return [v for v in self.app.control()
                if isinstance(v, dict) and v.get("m") == "pane.surface" and v["id"] not in self.done]

    def answer(self, input=True, **surface):
        self.app.wait(self.asked, what="the server's pane.surface")
        req = self.asked()[0]
        self.done.add(req["id"])
        assert req["a"] == {"id": "s1", "input": input}, req
        view = dict(read_only=False, option_as_alt="true")
        view.update(surface)
        self.app.send_msg(CONTROL, {"re": req["id"], "ok": {"surface": view}})

    def reply(self, rid):
        found = lambda: [v for v in self.cli.control() if isinstance(v, dict) and v.get("re") == rid]
        self.cli.wait(found, what="the reply to %d" % rid)
        return found()[0]

    def history(self):
        return self.cli.call("session.history", id="s1")["text"]

    def wait_text(self, text):
        self.cli.wait(lambda: text in self.history(), what=repr(text))
