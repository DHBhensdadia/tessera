"""never reuse a session id, and let a deleted resource take its rule targets

Phase 5.2, decision D6. Two defects found measuring before the inspector made rules about
sessions something a person writes (plan 5.2 §1d):

* ``session`` had no ``AUTOINCREMENT``, so SQLite gave the largest deleted id to the next
  row. Expansion and component deletion remove sessions routinely, and a rule naming
  sessions 2 and 3 named two *different* sessions after the component was rebuilt.
* ``constraint_target.target_id`` has no foreign key (2.7b), and nothing removed a target
  when what it named was deleted. That held for all five kinds, not only sessions, and a rule
  left with no targets either means *everyone* or no longer loads.

Three steps, in order:

1. **Repair what is already broken.** A rule all of whose targets name nothing is deleted;
   targets naming nothing are removed from every other rule. A target that already points at a
   row which *reused* the id cannot be told apart from a correct one, and is left: no stored
   fact distinguishes them.
2. **Rebuild ``session`` with ``AUTOINCREMENT``.** Batch mode copies every row with its id, and
   SQLite sets the sequence to the largest id copied, so the next session starts above every
   session that exists.
3. **One trigger per target table**, which does on every later delete what step 1 did once.
   The SQL is written out here rather than imported from the models, because a migration must
   keep building what it built when it was written. The drift test compares the two.

Revision ID: b3aa1f2b00b8
Revises: a991295bbdf9
Create Date: 2026-12-05 22:02:10.933871

"""

from collections.abc import Sequence

from alembic import op

revision: str = "b3aa1f2b00b8"
down_revision: str | Sequence[str] | None = "a991295bbdf9"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


#: (target kind, the table it names), as of this revision.
TARGET_TABLES = (
    ("session", "session"),
    ("instructor", "instructor"),
    ("group", "student_group"),
    ("room", "room"),
    ("course", "course"),
)


def _dangling(kind: str, table: str, alias: str) -> str:
    return (
        f"{alias}.target_kind = '{kind}' "
        f"AND NOT EXISTS (SELECT 1 FROM {table} WHERE {table}.id = {alias}.target_id)"
    )


def _trigger(kind: str, table: str) -> str:
    return f"""CREATE TRIGGER {table}_takes_its_rule_targets AFTER DELETE ON {table}
BEGIN
    DELETE FROM "constraint"
    WHERE id IN (
        SELECT constraint_id FROM constraint_target
        WHERE target_kind = '{kind}' AND target_id = OLD.id
    )
    AND NOT EXISTS (
        SELECT 1 FROM constraint_target AS other
        WHERE other.constraint_id = "constraint".id
        AND NOT (other.target_kind = '{kind}' AND other.target_id = OLD.id)
    );
    DELETE FROM constraint_target WHERE target_kind = '{kind}' AND target_id = OLD.id;
END"""


def upgrade() -> None:
    """Upgrade schema."""
    def names_nothing(alias: str) -> str:
        return " OR ".join(f"({_dangling(k, t, alias)})" for k, t in TARGET_TABLES)


    # 1. Rules about nothing but things that no longer exist. Foreign keys are off while a
    #    migration runs (env.py), so the cascade to their targets is written out.
    op.execute(
        f"""
        CREATE TEMPORARY TABLE rules_about_nothing AS
        SELECT DISTINCT target.constraint_id AS id FROM constraint_target AS target
        WHERE ({names_nothing('target')})
        AND NOT EXISTS (
            SELECT 1 FROM constraint_target AS other
            WHERE other.constraint_id = target.constraint_id AND NOT ({names_nothing('other')})
        )
        """
    )
    op.execute(
        "DELETE FROM constraint_target WHERE constraint_id IN (SELECT id FROM rules_about_nothing)"
    )
    op.execute('DELETE FROM "constraint" WHERE id IN (SELECT id FROM rules_about_nothing)')
    op.execute("DROP TABLE rules_about_nothing")
    op.execute(f"DELETE FROM constraint_target AS target WHERE {names_nothing('target')}")

    # 2. Monotonic session ids.
    with op.batch_alter_table(
        "session", recreate="always", table_kwargs={"sqlite_autoincrement": True}
    ):
        pass

    # 3. And from now on, on every delete.
    for kind, table in TARGET_TABLES:
        op.execute(_trigger(kind, table))


def downgrade() -> None:
    """Downgrade schema.

    The triggers go and session ids become reusable again. The rules step 1 deleted do not
    come back: they were about rows that no longer existed, and nothing recorded them.
    """
    for _kind, table in TARGET_TABLES:
        op.execute(f"DROP TRIGGER IF EXISTS {table}_takes_its_rule_targets")

    with op.batch_alter_table("session", recreate="always"):
        pass
