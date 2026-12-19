#!/usr/bin/python3
"""Check i3 resource-based binding suppression without a window manager or X."""

from contextlib import ExitStack
import importlib.machinery
import importlib.util
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch


TOP = Path(__file__).resolve().parents[1]
SHIPPED = TOP / "usr/share/regolith"
loader = importlib.machinery.SourceFileLoader(
    "wm_partials", str(TOP / "scripts/regolith-wm-partials")
)
spec = importlib.util.spec_from_loader(loader.name, loader)
partials = importlib.util.module_from_spec(spec)
loader.exec_module(partials)


class BindingNoneTest(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        self.work = Path(stack.enter_context(tempfile.TemporaryDirectory()))
        self.root = self.work / "root-config"
        self.shipped = self.work / "shipped"
        self.user = self.work / "user"
        stack.enter_context(patch.dict(os.environ, {"XDG_RUNTIME_DIR": str(self.work)}, clear=True))
        stack.enter_context(patch.object(partials, "I3_ROOT_CONFIG", os.fsencode(self.root)))

    def write(self, wm, resources):
        shipped = [self.shipped / layer / "config.d" for layer in ("common", wm)]
        user = [self.user / layer / "config.d" for layer in ("common-wm", wm)]
        with patch.object(partials, "x_resources", side_effect=resources) as lookup:
            output = partials.write_partials(
                wm.encode(), list(map(os.fsencode, shipped)), list(map(os.fsencode, user))
            )
        self.assertIsNotNone(output, "regolith-wm-partials did not write its output")
        if wm == "sway":
            lookup.assert_not_called()
        # One file per partial, included in this order
        return b"".join(Path(os.fsdecode(path)).read_bytes() for path in output)

    def fixture(self, layer, name, data):
        path = layer / "config.d" / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        return path

    def section(self, path, contents):
        return b"# " + os.fsencode(path) + b"\n" + contents

    def test_shipped_partials_are_byte_identical_without_none(self):
        self.shipped = SHIPPED
        for wm in ("i3", "sway"):
            with self.subTest(wm=wm):
                self.root.write_bytes((TOP / "etc/regolith" / wm / "config").read_bytes())
                expected = b""
                for layer in ("common", wm):
                    for path in sorted((SHIPPED / layer / "config.d").iterdir(), key=os.fsencode):
                        contents = path.read_bytes()
                        if not contents.endswith(b"\n"):
                            contents += b"\n"
                        expected += self.section(path, contents)
                self.assertEqual(self.write(wm, lambda names: dict.fromkeys(names, b"F12")),
                                 expected)

    def test_shipped_terminal_binding_is_switched_off_in_i3_only(self):
        name = b"wm.binding.terminal"
        self.shipped = SHIPPED
        live = (b"bindsym $mod+$wm.binding.terminal exec --no-startup-id "
                b"systemd-run --user --scope $wm.program.terminal\n")
        for wm in ("i3", "sway"):
            with self.subTest(wm=wm):
                self.root.write_bytes((TOP / "etc/regolith" / wm / "config").read_bytes())
                baseline = self.write(wm, lambda names: {})
                self.assertIn(live, baseline)
                for value in (b"none", b"NONE", b" \tNoNe\t "):
                    with self.subTest(value=value):
                        expected = baseline
                        if wm == "i3":
                            expected = baseline.replace(
                                live, b"# switched off, " + name + b" is none: " + live
                            )
                        self.assertEqual(
                            self.write(wm, lambda names: {key: value for key in names if key == name}),
                            expected,
                        )

    def test_user_mode_flags_bindcode_and_continuation(self):
        path = self.fixture(
            self.user / "i3", "90_resize",
            b'set_from_resource $key wm.binding.user_resize 42\n'
            b'mode "resize" {\n'
            b'    bindcode --release --whole-window $mod+$key \\\n'
            b'        exec --no-startup-id \\\n'
            b'        resize-tool\n'
            b'    bindsym Escape mode "default"\n'
            b'}\n',
        )
        expected = (
            b'set_from_resource $key wm.binding.user_resize 42\n'
            b'mode "resize" {\n'
            b'# switched off, wm.binding.user_resize is none: '
            b'bindcode --release --whole-window $mod+$key \n'
            b'#         exec --no-startup-id \n'
            b'#         resize-tool\n'
            b'    bindsym Escape mode "default"\n'
            b'}\n'
        )
        self.assertEqual(self.write("i3", lambda names: dict.fromkeys(names, b"none")),
                         self.section(path, expected))

    def test_root_and_last_assignment_with_uppercase_and_crlf(self):
        # Each partial is a file of its own: i3 resolves a partial's variables
        # from its own last assignment, else from the partials before it, else
        # from the root configuration. A later partial changes nothing above it.
        self.root.write_bytes(
            b"set $root F1\r\n"
            b"SET_FROM_RESOURCE $ROOT wm.binding.root F2\r\n"
            b"set_from_resource $restored wm.binding.root F3\r\n"
        )
        early = self.fixture(
            self.shipped / "common", "10_keys",
            b"BINDSYM $mod+$Root nop root\r\n"
            b"bindsym $mod+$restored nop restored\r\n"
            b"bindsym $mod+$late nop late\r\n",
        )
        late = self.fixture(
            self.user / "i3", "90_keys",
            b"bindsym $mod+$late nop late-own\r\n"
            b"bindsym $mod+$restored nop restored-own\r\n"
            b"SET $RESTORED F4\r\n"
            b"set_from_resource $late wm.binding.missing F5\r\n"
            b"SET_FROM_RESOURCE $LATE wm.binding.root F6\r\n",
        )
        expected_early = (
            b"# switched off, wm.binding.root is none: BINDSYM $mod+$Root nop root\r\n"
            b"# switched off, wm.binding.root is none: bindsym $mod+$restored nop restored\r\n"
            b"bindsym $mod+$late nop late\r\n"
        )
        expected_late = (
            b"# switched off, wm.binding.root is none: bindsym $mod+$late nop late-own\r\n"
            b"bindsym $mod+$restored nop restored-own\r\n"
            b"SET $RESTORED F4\r\n"
            b"set_from_resource $late wm.binding.missing F5\r\n"
            b"SET_FROM_RESOURCE $LATE wm.binding.root F6\r\n"
        )
        self.assertEqual(
            self.write("i3", lambda names: {key: b"none" for key in names if key == b"wm.binding.root"}),
            self.section(early, expected_early) + self.section(late, expected_late),
        )

    def test_missing_and_prefix_resources_keep_their_bindings(self):
        definitions = (
            b"set_from_resource $key wm.binding.key F1\n"
            b"set_from_resource $key_alt wm.binding.key.alt F2\n"
            b"set_from_resource $absent wm.binding.missing F3\n"
        )
        path = self.fixture(
            self.shipped / "i3", "20_keys",
            definitions + b"bindsym $key nop short\nbindsym $key_alt nop long\n"
            b"bindsym $absent nop missing\n",
        )
        expected = (definitions + b"# switched off, wm.binding.key is none: bindsym $key nop short\n"
                    b"bindsym $key_alt nop long\nbindsym $absent nop missing\n")
        resources = {b"wm.binding.key": b"none", b"wm.binding.key.alt": b"F12"}
        self.assertEqual(
            self.write("i3", lambda names: {key: resources[key] for key in names if key in resources}),
            self.section(path, expected),
        )


if __name__ == "__main__":
    unittest.main(verbosity=2)
