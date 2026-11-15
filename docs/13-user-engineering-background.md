# 13 — Project Owner: Relevant Engineering Background

This document gives AI assistants enough context to calibrate technical explanations and recommendations. It is not a résumé and should not be used to infer personal details unrelated to the project.

## Professional background

- Professional gameplay C++ programmer at a mid-sized game studio.
- Experience maintaining and extending a large in-house game engine/codebase.
- Comfortable with C++ application architecture, debugging, profiling, asynchronous work, worker pools, and client/server systems.
- Has built internal developer tools and UI using ImGui.
- Has worked with CMake and common C++ libraries; familiarity with Bullet physics.
- Has some prior exposure to C#, ASP.NET, Java/Spring, JavaScript/React, Python, and SQL, but C++ is the strongest professional language.
- Has used OpenGL/GLSL at a basic project level; does not need graphics/API concepts explained unless directly relevant.

## Flutter/Dart familiarity

- New to Flutter and Dart at project start.
- Understands general software engineering and architecture; do not explain programming fundamentals as if to a beginner.
- Explain Flutter-specific concepts (widget tree, declarative UI, state management, isolates, platform channels, plugin lifecycle) clearly and relate them to familiar C++/C#/React ideas where useful.
- Be explicit when a Flutter abstraction hides meaningful Android or Windows behavior.

## Working preferences

- Prefers precise, structured, technically grounded advice.
- Wants assumptions challenged and trade-offs explained rather than receiving automatic reassurance.
- Values maintainable, decoupled code, but does not want unnecessary enterprise architecture.
- Prefers explanations of what a component does and why, not API memorization.
- Likes practical implementation tracks and incremental milestones.
- Wants the AI assistant to behave as a capable engineering partner: review architecture, identify risks, implement scoped slices, test, and explain limitations honestly.

## Implications for AI assistance

- It is appropriate to discuss interfaces, dependency boundaries, async behavior, filesystem semantics, Git internals, concurrency, and test strategy at an intermediate/advanced software-engineering level.
- Explain Dart/Flutter idioms when introducing them, especially where they differ from C++.
- Avoid writing all code in a single large response. Prefer repository-aware incremental changes.
- Do not assume the owner wants C++ just because it is their strongest language; Flutter/Dart is the chosen direction unless reconsidered deliberately.
