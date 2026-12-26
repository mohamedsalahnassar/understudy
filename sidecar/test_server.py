"""Standard-library-only sidecar regressions. No MLX or model downloads."""
from pathlib import Path
import subprocess
import sys
import unittest


class WorkerTests(unittest.TestCase):
    def test_hung_worker_exits(self):
        result = subprocess.run([sys.executable, "-c",
                                 "import server, time; server.HOST.submit(time.sleep, 30, timeout=0.1)"],
                                cwd=Path(__file__).parent, timeout=5, capture_output=True)
        self.assertEqual(result.returncode, 124, result.stderr)


class PictureTests(unittest.TestCase):
    """Screenshots only: see GHSA-rr9w-vmjp-9cg9 and the note in decode_image."""

    def test_only_png_and_jpeg_are_opened(self):
        try:
            from PIL import Image
        except ImportError:
            self.skipTest("Pillow is not installed")
        import base64
        import io
        import server

        def encoded(kind):
            out = io.BytesIO()
            Image.new("RGB", (40, 40)).save(out, kind)
            return base64.b64encode(out.getvalue()).decode()
        for kind in ("PNG", "JPEG"):
            self.assertEqual(server.decode_image(encoded(kind))[1], (40, 40))
        for kind in ("TIFF", "GIF", "BMP"):
            with self.assertRaises(Exception):
                server.decode_image(encoded(kind))

    def test_image_math_is_never_used(self):
        self.assertNotIn("ImageMath", (Path(__file__).parent / "server.py").read_text())


class AbstainTests(unittest.TestCase):
    """The tree model may say that the target is not on this screen."""
    TREE = '@e1 text "Success"\n@e2 button "OK"'

    def decide(self, step, tree, *answers):
        from unittest.mock import patch
        import server
        replies, self.schemas = list(answers), []

        def generate(messages, images, max_tokens, schema=None):
            self.schemas.append(schema)
            return replies.pop(0)
        with patch.object(server.HOST, "ensure"), patch.object(server.HOST, "generate", generate):
            return server.decide_tree({"step": step, "tree_text": tree})

    def test_the_model_can_answer_none(self):
        out = self.decide("I open the cart", self.TREE, '{"a":"tap","r":"none"}')
        self.assertEqual(out["action"], "none")
        self.assertIn("none", self.schemas[0]["properties"]["r"]["enum"])

    def test_a_tap_needs_confirmation(self):
        self.assertEqual(self.decide("I open the cart", self.TREE, '{"a":"tap","r":"@e2"}', '{"answer":"no"}')["action"], "none")
        self.assertEqual(self.decide("I open the cart", self.TREE, '{"a":"tap","r":"@e2"}', "gibberish")["action"], "none")
        out = self.decide("I close the message", self.TREE, '{"a":"tap","r":"@e2"}', '{"answer":"yes"}')
        self.assertEqual((out["action"], out["ref"]), ("tap", "e2"))

    def test_nothing_is_typed_into_something_that_is_no_input(self):
        self.assertEqual(self.decide('I enter "Ann" into the name field', self.TREE)["action"], "none")
        tree = self.TREE + '\n@e3 textField "City"'
        self.assertEqual(self.decide('I enter "Ann" into the name field', tree, '{"a":"type","r":"none"}')["action"], "none")
        self.assertEqual(self.schemas[0]["properties"]["r"]["enum"], ["@e3", "none"])


class VisibleTests(unittest.TestCase):
    """Anything but a clear yes means that the target is not there."""
    def test_only_yes_counts(self):
        from unittest.mock import patch
        import server
        for raw, expected in [('{"answer":"yes"}', True), ('{"answer":"no"}', False), ("gibberish", False)]:
            with patch.object(server.HOST, "ensure"), patch.object(server, "decode_image", return_value=(None, (1, 1))), \
                    patch.object(server.HOST, "generate", return_value=raw):
                self.assertIs(server.visible({"step": "I open the cart", "image_b64": "x"})["visible"], expected)
        with self.assertRaises(server.BadRequest):
            server.visible({"step": "I open the cart"})


class WarmTests(unittest.TestCase):
    """Both models stay loaded if there is room, so warming one ahead isn't undone by the other."""
    def loads(self, keep, *wanted):
        import types
        from unittest.mock import patch
        import server
        loaded = []
        core = types.SimpleNamespace(clear_cache=lambda: None)
        fakes = {"mlx": types.SimpleNamespace(core=core), "mlx.core": core,
                 "mlx_vlm": types.SimpleNamespace(load=lambda m: (loaded.append(m), (f"model {m}", f"processor {m}"))[1])}
        host = server.ModelHost()
        with patch.dict(sys.modules, fakes), patch.object(server, "KEEP_MODELS", keep), patch.object(host, "_warm_up"):
            for m in wanted:
                host.ensure(m)
                self.assertEqual((host.model_id, host.model, host.processor), (m, f"model {m}", f"processor {m}"))
        return loaded

    def test_two_models_are_loaded_once(self):
        self.assertEqual(self.loads(2, "v", "t", "v", "t"), ["v", "t"])

    def test_a_small_mac_swaps(self):
        self.assertEqual(self.loads(1, "v", "t", "v"), ["v", "t", "v"])

    def test_warming_never_evicts_the_vision_model(self):
        from unittest.mock import patch
        import server
        for keep, expected in [(1, [server.VISION_MODEL]), (2, [server.VISION_MODEL, server.TREE_MODEL])]:
            with patch.object(server, "KEEP_MODELS", keep), patch.object(server.HOST, "ensure") as ensure:
                server.warm({})
                self.assertEqual([c.args[0] for c in ensure.call_args_list], expected)


class AuthenticationTests(unittest.TestCase):
    def test_offline_overrides_environment(self):
        import os
        subprocess.run([sys.executable, "-c",
                        "import server, os; assert os.environ['HF_HUB_OFFLINE'] == '1'"],
                       env={**os.environ, "HF_HUB_OFFLINE": "0"}, cwd=Path(__file__).parent, timeout=5, check=True)

    def test_health_post_and_shutdown_require_authentication(self):
        import http.client
        import threading
        from unittest.mock import patch
        import hashlib
        import hmac
        import json
        import secrets
        import server
        token = b"test-token"

        def call(method, path, body=None):
            nonce = secrets.token_hex(16)
            proof = hmac.digest(token, f"request:{nonce}:{method}:{path}".encode(), hashlib.sha256).hex()
            client = http.client.HTTPConnection("127.0.0.1", httpd.server_port, timeout=2)
            client.request(method, path, body, {"Content-Type": "application/json", "X-Sidecar-Nonce": nonce, "Authorization": "Bearer " + proof})
            answer = json.loads(client.getresponse().read())
            client.close()
            return answer
        with patch.object(server, "TOKEN", token), server.Server(("127.0.0.1", 0), server.Handler) as httpd:
            thread = threading.Thread(target=httpd.serve_forever, daemon=True)
            thread.start()
            try:
                for method, path in [("GET", "/health"), ("POST", "/tree"), ("POST", "/shutdown")]:
                    client = http.client.HTTPConnection("127.0.0.1", httpd.server_port, timeout=2)
                    client.request(method, path)
                    self.assertEqual(client.getresponse().status, 401)
                    client.close()
                self.assertTrue(call("GET", "/health")["ok"])
                self.assertEqual(call("POST", "/tree", "{}")["action"], "none")
            finally:
                httpd.shutdown()
                thread.join(timeout=2)
