# GardenWatch

### A Final Fantasy XI Gardening Companion

**An Ashita v4 addon for monitoring and managing classic Mog House flowerpot gardening.**

*Grown with love for CatsEyeXI by Elias and Shaddam.*

---

## Overview

GardenWatch is a gardening companion addon for Final Fantasy XI, initially developed for CatsEyeXI using VanaCore's Ashita v4 compatibility environment.

The project aims to make classic Mog House gardening easier to monitor, understand, and enjoy through a clean graphical interface.

GardenWatch brings flowerpot inventory information, plant growth stages, development timers, and crystal-feeding information together in one convenient location.

The long-term goal is to create a useful gardening tool that can help encourage participation in gardening and contribute to a more active in-game gardening economy.

## Current Development Status

**Version:** 0.2.1 Alpha  
**Platform:** Ashita v4 Lua addon  
**Environment:** CatsEyeXI / VanaCore  
**Status:** Active development

The current alpha has been successfully loaded and tested in-game.

### Implemented Features

- Scans Mog Safe and Mog Safe 2 for flowerpots.
- Identifies flowerpot types and planted seed varieties.
- Displays plant growth stages and estimated time until the next stage.
- Displays planting timestamps and plant strength.
- Tracks installed and dried flowerpot states.
- Reads available crystal-feeding information.
- Displays an overview of the player's garden.
- Provides a graphical interface with Garden, Overview, History, Settings, and About tabs.
- Supports a resizable window and responsive layout.
- Observes outgoing plant-examination requests made through normal in-game interaction.

The current version is informational. It does not independently perform gardening actions on behalf of the player.

## Planned Development

The following features are proposed for future versions. They have not yet been implemented and are subject to CatsEyeXI staff review and approval where required.

### Context-Sensitive Flowerpot Menu

A right-click menu on individual flowerpots, offering actions appropriate to the selected plant and its current growth stage.

### Plant Examination

Allow the player to initiate an examination of an individual flowerpot directly through GardenWatch.

An optional attended examination-all function is also being considered.

### Crystal Feeding

Allow the player to select an eligible crystal from available storage and feed it to a flowerpot when the plant reaches the appropriate growth stage.

### Harvesting

Provide a convenient way to harvest mature plants.

### Flowerpot Clearing

Allow the player to clear an occupied flowerpot when appropriate, with an explicit confirmation before destructive actions.

### Gardening History and Statistics

Expand the history and statistics features to help players understand their gardening results and contribute useful observations about classic flowerpot gardening.

## Design Principles

GardenWatch is being developed with the following principles:

- Player control: Gameplay actions should always require an intentional player action.
- Transparency: The addon should clearly communicate what it reads and what actions it performs.
- No unattended automation: GardenWatch is not intended to perform gardening tasks while the player is absent.
- Compatibility: Maintain compatibility with the standard Ashita v4 Lua addon environment supported by VanaCore.
- Compliance: Proposed active functionality will be submitted for CatsEyeXI review before implementation and use where approval is required.

## Installation

The addon is designed to be installed as a standard Ashita v4 addon in:

`addons\ashita\gardenwatch\`

The current development command is:

`/gardenwatch`

Additional installation instructions will be provided with stable releases.

## Compatibility and Scope

GardenWatch currently targets classic Mog House flowerpot gardening.

It is not intended to manage Mog Garden activities or other unrelated gardening systems.

The initial development target is CatsEyeXI using VanaCore's Ashita compatibility layer.

## Project Roadmap

| Milestone | Description | Status |
|---|---|---|
| 0.1.x | Initial inventory scanning and diagnostics | Complete |
| 0.2.0 | First graphical interface alpha | Complete |
| 0.2.1 | Responsive interface improvements | Complete |
| 0.3.0 | Context-sensitive flowerpot interface | Planned |
| 0.4.x | Reviewed and approved interactive actions | Pending review |
| 1.0.0 | Stable release | Future goal |

Milestones and timelines may change as development and testing continue.

## Approval and Review

GardenWatch is being developed with respect for CatsEyeXI's addon policies.

The current read-only functionality and the proposed future interactive features are being treated as separate development scopes.

We intend to submit the source code and proposed functionality to CatsEyeXI staff for review and tier classification before introducing features that perform active gameplay actions.

No claim of staff approval or official endorsement is made.

## Credits

**Grown with love by Elias and Shaddam.**

Created out of a love for Final Fantasy XI, classic gardening, experimentation, and the possibility of building something useful for the CatsEyeXI community.

