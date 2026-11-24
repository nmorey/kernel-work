# Kernel Work

Tools and workflows for maintaining, patching, and testing SUSE and upstream Linux kernel branches.

## Language

### Build Configuration

**Build Options**:
The set of compiler, architecture, target subtree, and execution parameters governing Linux kernel build operations.
_Avoid_: Compile settings, make arguments

**LinuxBuildOpts**:
The core model object encapsulating build configuration and parameters for Linux kernel compilation actions.
_Avoid_: Build profile, compile options

**BuildOpts**:
The command-line interface adapter that parses build-related command-line flags and populates a LinuxBuildOpts instance.
_Avoid_: Flag parser, build arguments

### Deployment

**KernelDeployer**:
The runner module that orchestrates compiling, staging, transferring, and booting a Linux kernel on a deployment target.
_Avoid_: Deployment service, installer script, installer

### Commit Resolution

**CommitResolver**:
The domain module that parses heterogeneous commit, CVE, Bugzilla, and file references into ordered Commit entities.
_Avoid_: Commit parser, ref locator, SHA resolver

### Environment & Coordination

**Toolbox**:
The coordinator module that encapsulates repository paths, on-demand branch validation, and collaborator lifecycle (Linux, KernelSource, Workflow, Deployer, CommitResolver, CveTracker, BugzillaClient).
_Avoid_: Context, service container, environment manager

### CVE Lifecycle

**CveCoordinator**:
The domain module that coordinates Bugzilla synchronization, comment parsing, cache reconciliation, branch state machines, and resolved-bug purging.
_Avoid_: CveService, CveManager, BugzillaSyncer

### Patch Series Discovery

**LoreSeriesResolver**:
The domain module that discovers and resolves multi-patch series by scraping public-inbox archives (lore.kernel.org / patch.msgid.link) and matching sibling patches in Git history.
_Avoid_: Series scraper, lore fetcher, patch series finder

### Commit Filtering

**CommitFilter**:
The query specification module that defines, formats, and executes git commit filtering criteria across git revisions, subtrees, and message patterns.
_Avoid_: Commit matcher, rev-list filter, search params





