# Agent execution protocol

## Governing principle

**Use the minimum process that keeps expected repair cost acceptably low. Planning is valuable when it reduces uncertainty, coordination cost, or likely rework—not as ceremony.**

The repository has two independent macOS apps. Follow root and applicable scoped instructions, then load only task-relevant docs, source, and tests.

## Core loop

Understand → route context → classify → plan as needed → implement → targeted validation → review → canonical validation → update durable truth → checkpoint.

Classify by ambiguity, blast radius, coupling, architectural novelty, failure cost, and testability. Begin with the lightest mode that can detect and correct a wrong assumption safely.

## Modes

### PATCH

For localized, low-coupling, understood work with clear acceptance and straightforward verification:

1. Inspect the relevant source/docs/tests.
2. Make the smallest coherent change.
3. Run targeted validation, review the diff, and run the applicable canonical validation.
4. Update durable docs only if their truth changed; checkpoint with a logical commit when appropriate.

No persistent plan file is needed.

### FEATURE

For coordinated work across files/components or dependent steps while the architecture remains understood, keep a concise in-context plan for acceptance, affected components/contracts, sequence, validation, and material uncertainty. Implement in small, testable slices and reassess after meaningful progress. Use a task file only when handoff, multiple agents/commits, or recovery justifies it.

### PROJECT

For architecture/shared contracts, migrations, persistence, security/trust, concurrency, recovery, major integrations, substantial uncertainty, or tightly coupled phases:

1. Create a temporary task file from `.agent/tasks/_TEMPLATE.md` before coding.
2. Investigate relevant current behavior and record verified facts with links.
3. Define acceptance, preserved behavior, invariants, affected surfaces, phases, and validation.
4. Adversarially review unsupported assumptions, missing contracts/tests, compatibility, security, state, race/recovery risks, duplication, sequencing, scope, and verifiability. Revise the task file with resolved decisions and concise reasons.
5. Implement one phase at a time. Validate and review each; checkpoint independently sound work when appropriate. Keep continuation state useful and current.
6. At completion, run cumulative/integration validation, review the full diff and commit series, update canonical docs, move genuine remaining work to the appropriate backlog or owner, and delete the completed task file.

Git preserves completed history; task files are temporary recovery notes.

### BATCH

For multiple independently completable outcomes, triage the full batch once for shared causes, dependencies, conflicts, and overlapping ownership. Cluster/order the units and classify each independently as PATCH, FEATURE, or PROJECT. Execute logical units separately. BATCH is orchestration, not a complexity level; durable batch memory is only for warranted handoff or recovery.

## Replanning and delegation

Replan when assumptions/contracts prove false, scope expands materially, unexpected dependencies appear, two repairs fail for the same cause, unrelated refactors become prerequisites, a durable contract/migration emerges, the correctness invariant is unclear, or context is dominated by obsolete investigation. Preserve verified work, record new evidence, adjust the mode/plan, and continue from a known-good state.

Delegation is optional. Parallelize independent discovery, investigation, and review; parallelize implementation conservatively. Do not concurrently change coupled contracts/shared state without stable boundaries. The coordinating agent owns integrated architecture, sequencing, synthesis, and final validation. Subagent output is evidence to verify.

## Validation and evidence

Use the supported Swift toolchain and commands from the package manifests, root Makefile, project READMEs, and CI workflow. At the repository root, `make build && make test` is the aggregate build/test gate; CI currently performs build and test per project on macOS. A passing compile/test does not prove audio hardware, OS permission, HID, signing, UI appearance, or deployment behavior.

Select checks for the changed surface:

- Logic/state: focused tests and affected integration path.
- API/module/event contracts: producers, consumers, contract tests, and type/build checks.
- Persistence/security/concurrency/recovery: invariants, failure paths, and actual recovery where relevant.
- UI/platform/external integration: automated checks plus direct interaction/appearance/platform/integration validation where required.
- PROJECT: cumulative integration and the canonical gate.

Do not add or run tests for unrelated behavior. Report directly exercised acceptance surfaces and material unverified surfaces; do not imply CI covers anything it does not exercise. A canonical gate proves only what it runs.

## Git, docs, and definition of done

Inspect Git status before editing. Preserve pre-existing work and generated artifacts. Never reset, clean, stash, overwrite, discard, or commit unrelated user changes. Stage and commit only agent-owned, independently sound work; use logical checkpoints when useful and keep canonical docs with the change where practical.

Source/config/schema own facts they already encode; tests are behavioral evidence. Permanent architecture docs own responsibility, boundaries, contracts, invariants, lifecycle, and navigation. Root/scoped instructions own routing; READMEs primarily serve users; active task files own temporary continuation state; Git owns completed history. Update only the canonical owner when durable truth changes. Prefer derived checks for stable doc/source relationships only when they save more effort than they add; manual review is sufficient for this small documentation surface.

Before finishing, review the diff, confirm references and claims against current source/config/tests, complete acceptance, record limitations, and remove completed temporary task files. Ask for approval only when a required action exceeds current authorization or a genuine external permission boundary blocks the requested work; otherwise proceed with safe, reversible work.
