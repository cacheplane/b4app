"""Exercise the ECS startup checks and process boundaries with synthetic values only."""

import subprocess
from pathlib import Path
import unittest
from uuid import uuid4

HERE = Path(__file__).resolve().parent
CA = "/etc/ssl/certs/rds-global-bundle.pem"
DB = f"postgres://b4hub_app:synthetic-pass@b4hub-test.example123.us-east-2.rds.amazonaws.com:5432/b4hub?sslmode=verify-full&sslrootcert={CA}"
ENV = dict(
    AWS_REGION="us-east-2",
    AWS_EXECUTION_ENV="AWS_ECS_FARGATE",
    AWS_CONTAINER_CREDENTIALS_RELATIVE_URI=f"/v2/credentials/{uuid4()}",
    B4_PREVIEW_BUCKET="b4-preview-abcdef123456-data",
    B4HUB_INVITED_ORG=str(uuid4()),
    B4HUB_INVITED_OWNER=str(uuid4()),
    DATABASE_URL=DB,
)


class SharedWebTests(unittest.TestCase):
    def launch(self, script, **changes):
        # Intercept the application exec. Only the private home uses the filesystem.
        source = (
            """
        source hosted/shared-web.sh
        exec() {
            printf '%s\\n' "$*"
            compgen -e
        }
        validate
        isolate
        trap 'rmdir "$HOME"' EXIT
        B4HUB_PROJECT_STORAGE_TOKEN=fixture_write B4HUB_PROJECT_RESTORE_TOKEN=fixture_read
        """
            + script
        )
        return subprocess.run(
            ["/bin/bash", "-c", source],
            env={**ENV, **changes},
            cwd=HERE.parent,
            text=True,
            capture_output=True,
            timeout=5,
        )

    def test_one_final_line_feed_is_removed_before_handoff(self):
        for value in [DB, DB + "\n"]:
            result = self.launch(
                '[[ "$DATABASE_URL" == "$EXPECTED" ]] && companion',
                DATABASE_URL=value,
                EXPECTED=DB,
            )
            self.assertEqual(result.returncode, 0)
            self.assertIn("b4-project-hub", result.stdout)
            self.assertNotIn("synthetic-pass", result.stderr + result.stdout)

    def test_test_database_role_tls_region_and_account_pins_are_required(self):
        for change in (
            dict(DATABASE_URL=DB.replace("verify-full", "require")),
            dict(DATABASE_URL=DB.replace("b4hub-test", "b4hub-prod")),
            dict(DATABASE_URL=DB.replace("b4hub_app", "b4hub_owner")),
            dict(DATABASE_URL=DB + "&host=untrusted"),
            dict(DATABASE_URL=DB + "&host=untrusted\n"),
            dict(DATABASE_URL=DB + "\n\n"),
            dict(DATABASE_URL=DB + "\r\n"),
            dict(DATABASE_URL=DB + "\nother"),
            dict(DATABASE_URL="\n" + DB),
            dict(DATABASE_URL=DB.replace(CA, "/tmp/ca.pem")),
            dict(B4HUB_INVITED_OWNER=""),
            dict(B4HUB_INVITED_ORG="00000000-0000-0000-0000-000000000000"),
            dict(AWS_REGION="us-west-2"),
            dict(AWS_CONTAINER_CREDENTIALS_RELATIVE_URI="http://localhost"),
            dict(B4_PREVIEW_BUCKET="b4-preview-abcdef123456-vault"),
            dict(B4_PREVIEW_LOCAL_S3="http://localhost"),
            dict(AWS_ACCESS_KEY_ID="fixture"),
        ):
            with self.subTest(change=list(change)):
                result = self.launch("exit 0", **change)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("synthetic-pass", result.stderr + result.stdout)

    def test_only_storage_receives_ecs_identity_and_only_companion_receives_db(self):
        shared = {"B4HUB_PROJECT_STORAGE_TOKEN", "B4HUB_PROJECT_RESTORE_TOKEN"}
        services = [
            (
                "storage",
                "node storage.mjs",
                shared
                | {
                    "B4_PREVIEW_BUCKET",
                    "AWS_REGION",
                    "AWS_CONTAINER_CREDENTIALS_RELATIVE_URI",
                    "AWS_EC2_METADATA_DISABLED",
                },
            ),
            (
                "companion",
                "b4-project-hub",
                shared
                | {
                    "DATABASE_URL",
                    "B4HUB_INVITED_ORG",
                    "B4HUB_INVITED_OWNER",
                    "B4HUB_PROJECT_STORAGE_URL",
                },
            ),
            (
                "proxy",
                "caddy run --config hosted/Shared.Caddyfile --adapter caddyfile",
                set(),
            ),
        ]
        for function, expected, keys in services:
            result = self.launch(function, UNRELATED="sensitive")
            self.assertEqual(result.returncode, 0, result.stderr)
            cmd, *names = result.stdout.splitlines()
            self.assertEqual(cmd, expected)
            self.assertNotIn("UNRELATED", names)
            self.assertEqual(
                {
                    name
                    for name in names
                    if name.startswith(("B4", "AWS_", "DATABASE_"))
                },
                keys,
            )

    def test_only_the_project_edge_is_published(self):
        config = (HERE / "Shared.Caddyfile").read_text()
        self.assertIn("http://:8080", config)
        self.assertIn("b4-isolated-preview-v1", config)
        self.assertIn("respond 404", config)
        paths = [
            line.strip()
            for line in config.splitlines()
            if line.strip().startswith("path ")
        ]
        self.assertEqual(
            paths, ["path /hosted-beta", "path /v1/projects/*", "path /v1/phone/status"]
        )
        self.assertNotIn("127.0.0.1:8082", config)
        self.assertEqual(config.count("reverse_proxy 127.0.0.1:8081"), 2)
        self.assertIn("no-store", config)

    def test_project_proxy_accepts_full_size_backup_including_base64_and_metadata(self):
        # The Mac can send 8 MiB of distinct blobs in the initial commit.
        # Match the companion's 15 MiB limit on this ALB path. Only the older
        # API Gateway rehearsal has a 10 MiB transport limit.
        config = (HERE / "Shared.Caddyfile").read_text()
        projects = config.split("handle @projects {", 1)[1].split("reverse_proxy", 1)[0]
        limits = [
            int(line.split()[1])
            for line in projects.splitlines()
            if line.strip().startswith("max_size ")
        ]
        self.assertEqual(limits, [15 * 1024 * 1024])
        encoded = 4 * ((8 * 1024 * 1024 + 2) // 3)
        self.assertGreater(limits[0], encoded + 1000 * 2048)

    def test_package_has_a_dedicated_unprivileged_web_target_and_pinned_ca(self):
        docker = (
            (HERE / "Dockerfile")
            .read_text()
            .split(" AS shared-web\n", 1)[1]
            .split("\nFROM ", 1)[0]
        )
        self.assertIn("USER 10001:10001", docker)
        self.assertIn("COPY --chmod=0444 Preview/hosted/shared-web.sh", docker)
        self.assertIn("import('./storage.mjs')", docker)
        self.assertIn(CA, docker)
        self.assertIn("sha256sum", docker)
        self.assertIn(
            "https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem", docker
        )
        self.assertIn("shared-web.sh", docker)
        self.assertIn("caddy validate --config hosted/Shared.Caddyfile", docker)
        self.assertNotIn("supervisor.mjs", docker)
        self.assertNotIn("/build/debug/b4hub ", docker)
        package = (HERE / "package.sh").read_text()
        self.assertIn("--target shared-web", package)
        self.assertIn("shared-web.id", package)
        self.assertNotIn("docker push", package)
