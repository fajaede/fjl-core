import unittest
from unittest.mock import Mock, patch

import fjl_mcp


class FjlMcpTests(unittest.TestCase):
    def test_injects_default_path_for_local_and_auto_queries(self):
        docs_path = r"C:\Users\Taylor\Documents\FJL Notes"
        with patch.object(fjl_mcp, "DEFAULT_DOCS", docs_path):
            local = fjl_mcp.inject_default_path(
                '@MEM.LOCAL -> QUERY "Rotterdam" | FILTER no_pii'
            )
            auto = fjl_mcp.inject_default_path(
                '@MEM.AUTO -> QUERY "Rotterdam" | LIMIT 5'
            )

        self.assertEqual(
            local,
            '@MEM.LOCAL -> QUERY "Rotterdam" | PATH '
            '"C:\\Users\\Taylor\\Documents\\FJL Notes" | FILTER no_pii',
        )
        self.assertEqual(
            auto,
            '@MEM.AUTO -> QUERY "Rotterdam" | PATH '
            '"C:\\Users\\Taylor\\Documents\\FJL Notes" | LIMIT 5',
        )

    def test_preserves_explicit_path_and_does_not_inject_for_mesh(self):
        docs_path = r"C:\Users\Taylor\Documents\FJL Notes"
        explicit = '@MEM.LOCAL -> QUERY "Rotterdam" | PATH "./other"'
        mesh = '@MEM.MESH -> QUERY "Rotterdam"'

        with patch.object(fjl_mcp, "DEFAULT_DOCS", docs_path):
            self.assertEqual(fjl_mcp.inject_default_path(explicit), explicit)
            self.assertEqual(fjl_mcp.inject_default_path(mesh), mesh)

    def test_run_fjl_query_passes_injected_command_to_binary(self):
        docs_path = r"C:\Users\Taylor\Documents\FJL Notes"
        completed = Mock(returncode=0, stdout="gevonden", stderr="")
        with (
            patch.object(fjl_mcp, "DEFAULT_DOCS", docs_path),
            patch.object(fjl_mcp.subprocess, "run", return_value=completed) as run,
        ):
            output, is_error = fjl_mcp.run_fjl_query(
                '@MEM.LOCAL -> QUERY "Rotterdam"'
            )

        self.assertEqual(output, "gevonden")
        self.assertFalse(is_error)
        self.assertIn(
            f'PATH "{docs_path}"',
            run.call_args.args[0][1],
        )

    def test_configure_stdio_uses_utf8(self):
        streams = [Mock() for _ in range(3)]
        with (
            patch.object(fjl_mcp.sys, "stdin", streams[0]),
            patch.object(fjl_mcp.sys, "stdout", streams[1]),
            patch.object(fjl_mcp.sys, "stderr", streams[2]),
        ):
            fjl_mcp.configure_stdio()

        for stream in streams:
            stream.reconfigure.assert_called_once_with(
                encoding="utf-8",
                errors="replace",
            )


if __name__ == "__main__":
    unittest.main()
