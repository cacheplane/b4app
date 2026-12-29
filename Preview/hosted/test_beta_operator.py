"""Exercise the private operator with no cloud SDK, SSH, Docker or credentials."""

import base64
import hashlib
import json
import subprocess
import time
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import Mock, patch
from uuid import uuid4

import beta
import stack

NAME = "b4-preview-abcdef123456"
RUNTIME = "sha256:" + "1" * 64
BUILDER = "sha256:" + "2" * 64
ORIGIN = "https://abcd123456.execute-api.us-east-2.amazonaws.com"


class OperatorTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(TemporaryDirectory())).resolve()
        self.folder = self.root / "trial"
        self.folder.mkdir(mode=0o700)
        self.state = dict(
            name=NAME,
            project=str(uuid4()),
            started=int(time.time()),
            stack=f"arn:aws:cloudformation:{stack.REGION}:{stack.ACCOUNT}:stack/{NAME}/{uuid4()}",
        )
        self.info = dict(
            Instance="i-" + "1" * 17,
            Worker="i-" + "2" * 17,
            Endpoint=ORIGIN,
            Database=f"{NAME}.fixture.us-east-2.rds.amazonaws.com",
            RootSecret=f"arn:aws:secretsmanager:{stack.REGION}:{stack.ACCOUNT}:secret:rds!db-synthetic",
        )
        tags = dict(Name=NAME, Purpose=stack.PURPOSE, Mode=beta.MODE)
        self.desc = dict(
            StackName=NAME,
            StackId=self.state["stack"],
            StackStatus="CREATE_COMPLETE",
            Tags=[dict(Key=k, Value=v) for k, v in tags.items()],
            Outputs=[dict(OutputKey=k, OutputValue=v) for k, v in self.info.items()],
        )
        (self.folder / "origin").write_text(ORIGIN)
        self.pending = self.folder / "provider-pending"
        self.cf, self.s3 = Mock(), Mock()
        self.cf.describe_stacks.return_value = {"Stacks": [self.desc]}
        services = {"cloudformation": self.cf, "s3": self.s3}
        self.enterContext(
            patch.object(beta.pilot, "session", return_value=services.__getitem__)
        )
        self.enterContext(patch.object(beta.os, "umask"))
        self.printed = self.enterContext(patch("builtins.print"))
        self.process = self.enterContext(patch.object(beta, "subprocess"))

    def action(self, name):
        (self.folder / "state").write_text(json.dumps(self.state))
        beta.run(self.folder, name)

    def test_mode_origin_and_time_gate(self):
        mode = self.desc["Tags"].pop()
        with self.assertRaises(ValueError):
            self.action("destroy")
        self.desc["Tags"].append(mode)
        (self.folder / "origin").write_text("https://other.invalid")
        with self.assertRaises(ValueError):
            self.action("stage")
        (self.folder / "origin").write_text(ORIGIN)
        self.state["started"] -= 7201
        with self.assertRaises(ValueError):
            self.action("activate")
        self.cf.list_stack_resources.assert_not_called()
        self.assertFalse(self.process.mock_calls)
        self.process.check_output.return_value = b'{"state":"paused"}'
        self.action("inspect")

    def test_stage_pins_same_archive_and_both_images_on_each_host(self):
        images = self.root / "images"
        images.mkdir(mode=0o700)
        (images / "images").write_text(f"{RUNTIME} {BUILDER}\n")
        archive = images / "runtime.tgz"
        archive.write_bytes(b"fixture")
        (self.root / "ca.pem").write_bytes(b"test-ca")
        self.action("stage")
        self.s3.upload_file.assert_called_once_with(
            str(archive),
            NAME + "-stage",
            "runtime.tgz",
            ExtraArgs={
                "ExpectedBucketOwner": stack.ACCOUNT,
                "ServerSideEncryption": "AES256",
            },
        )
        digest = hashlib.sha256(b"fixture").hexdigest()
        for target in ["Instance", "Worker"]:
            host = "ec2-user@" + self.info[target]
            load, ca = [c for c in self.process.run.call_args_list if host in c.args[0]]
            self.assertEqual(
                load.args[0][-1],
                f"sudo bash -s -- {NAME}-stage {digest} {RUNTIME} {BUILDER}",
            )
            self.assertEqual(
                load.kwargs["input"], (beta.HERE / "beta-load.sh").read_bytes()
            )
            self.assertEqual(ca.kwargs["input"], b"test-ca")
        self.assertEqual((self.folder / "builder").read_text(), BUILDER)

    def test_worker_starts_paused_and_interruption_keeps_cleanup_fence(self):
        workspace = str(uuid4())
        (self.root / "workspace").write_text(workspace)
        (self.folder / "identity").write_text(json.dumps([str(uuid4()), str(uuid4())]))
        (self.folder / "builder").write_text(BUILDER)
        names = ("app", "owner", "worker", "seed", "store", "read", "secret")
        config = {name: str(i) * 64 for i, name in enumerate(names)}
        (self.folder / "credentials").write_text(json.dumps(config))
        key = b"fake-control-key-only"
        self.process.check_output.side_effect = [key, TimeoutError]
        with (
            patch.object(beta.sys, "stdin", isatty=lambda: False),
            self.assertRaises(TimeoutError),
        ):
            self.action("worker")
        env, control, staged = self.process.run.call_args_list
        self.assertEqual(control.kwargs["input"], key)
        self.assertIn(b"sslmode=verify-full", env.kwargs["input"])
        self.assertNotIn(config["owner"].encode(), env.kwargs["input"])
        grant = json.loads(staged.kwargs["input"])
        self.assertEqual(grant["workspace"], workspace)
        self.assertTrue(grant["paused"])
        self.assertEqual(grant["maxSubmissions"], 1)
        self.assertTrue(self.pending.is_file())
        with self.assertRaises(ValueError):
            self.action("destroy")
        self.cf.list_stack_resources.assert_not_called()
        self.process.check_output.side_effect = [b"", b"started"]
        self.action("resume")
        commands = [
            c.args[0][-1] for c in self.process.check_output.call_args_list[-2:]
        ]
        self.assertEqual(commands, ["sudo bash -s -- stop", "sudo bash -s -- start"])
        self.action("activate")
        self.assertEqual(
            json.loads(self.process.run.call_args.kwargs["input"]),
            dict(grant, paused=False),
        )
        self.action("pause")
        self.assertEqual(json.loads(self.process.run.call_args.kwargs["input"]), grant)
        self.assertNotIn(key.decode(), str(self.printed.mock_calls))

    def test_cleanup_requires_confirmed_inventory_and_survives_lost_key_removal_ack(
        self,
    ):
        self.pending.touch()
        clean = dict(state="drained", outstandingServers=0, unconfirmed=0)
        for change in (
            dict(state="inventory-unconfirmed"),
            dict(outstandingServers=1),
            dict(unconfirmed=1),
        ):
            self.process.check_output.return_value = json.dumps(
                {**clean, **change}
            ).encode()
            with self.assertRaises(ValueError):
                self.action("drain")
            self.assertTrue(self.pending.exists())
            self.process.run.assert_not_called()
        self.process.check_output.return_value = json.dumps(clean).encode()
        self.process.run.side_effect = [TimeoutError, None]
        with self.assertRaises(TimeoutError):
            self.action("drain")
        self.assertTrue(self.pending.exists())
        self.assertEqual(json.loads((self.folder / "drained").read_bytes()), clean)
        self.process.check_output.reset_mock()
        with self.assertRaises(ValueError):
            self.action("resume")
        self.action("drain")
        self.process.check_output.assert_not_called()
        self.assertFalse(self.pending.exists())


class LauncherTests(unittest.TestCase):
    def shell(self, source, *args):
        # Only Bash builtins and the explicit stubs can run.
        return subprocess.run(
            ["/bin/bash", "-s", "--", *args],
            input=source,
            env={"PATH": "/dev/null"},
            text=True,
            capture_output=True,
            timeout=5,
        )

    def test_worker_accepts_ssh_stdin_without_bash_source(self):
        result = self.shell((beta.HERE / "beta-worker.sh").read_text(), "invalid")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Worker check failed", result.stderr)

    def test_load_refuses_either_container_before_staging(self):
        script = (beta.HERE / "beta-load.sh").read_text()
        for present, expected in [
            ("b4-beta-worker", 1),
            ("b4-beta-web", 1),
            ("absent", 91),
        ]:
            mocks = f"""
            test() {{ return 0; }}
            docker() {{ [[ "$*" == "container inspect {present}" ]]; }}
            mktemp() {{ return 91; }}
            """
            result = self.shell(
                mocks + script, NAME + "-stage", "0" * 64, RUNTIME, BUILDER
            )
            self.assertEqual(result.returncode, expected, result.stderr)

    def test_web_reader_retains_base64_padding_and_url_query(self):
        secret = base64.b64encode(bytes(32)).decode()
        database = "postgres://b4hub_app:fake@db/b4preview" + beta.TLS
        # Execute the actual file parser, stopping before service startup.
        parser, sep, _ = (
            (beta.HERE / "beta-web.sh").read_text().partition("done < /run/b4beta/web")
        )
        self.assertTrue(sep)
        source = (
            "stat() { echo 600:0; }\n"
            + parser
            + 'done < "$1"\necho "$B4HUB_SECRET_KEY $DATABASE_URL"'
        )
        with TemporaryDirectory() as root:
            path = Path(root) / "web"
            path.write_bytes(
                beta.lines(dict(B4HUB_SECRET_KEY=secret, DATABASE_URL=database))
            )
            result = self.shell(source, path)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.strip(), f"{secret} {database}")
