# Swift shared packages

Local Swift packages shared by Agent Please's Apple apps live here. Keep one package per descriptive child directory, with its own `Package.swift`, sources, and tests. Add future shared Swift packages here rather than beside the app directories.

Keep app-specific UI, resources, entitlements, and lifecycle code in its owning app. Promote code here when an Apple app needs it as a separate package or a second app consumes it; do not create speculative packages.

Apps consume these packages through relative `.package(path:)` dependencies. When a package is added, renamed, or moved, update each app manifest plus the relevant mise tasks, Dependabot Swift directories, CI path filters, container ignore files, and repository documentation in the same change. Validate the package from its own directory with `swift test`.
