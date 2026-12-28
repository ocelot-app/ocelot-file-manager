# Security features, and the tests that check them

What Ocelot File Manager does to keep your files, your passwords and your
Mac safe. Each protection is enforced in the code and pinned by an
automated test in this repository: a change that breaks one fails the test
suite, and no change is merged with a failing suite. You can run every test
yourself (see [Checking it yourself](#checking-it-yourself)).

To report a problem, see [SECURITY.md](../SECURITY.md).

Tests are named as `Class / test`. Classes in `Tests/EngineTests` belong to
the target `OcelotTests`, the others to the target of their folder
(`PluginHostTests`, `FeaturesTests`).

## Your files

Nothing is overwritten, removed or moved without your say, even when the
disk changes while an operation runs.

| Protection | Test |
|---|---|
| A copy never writes over an existing file. | `FileCopierTests / testAnExistingTargetIsNeverWrittenOver` |
| Replace moves to the Trash only the item the conflict dialog showed; if that item changed or vanished since, nothing is replaced. | `DataSafetyTests / testReplaceRefusesADestinationThatChangedSinceThePlan`, `testReplaceRefusesADestinationRewrittenSinceThePlan`, `testReplaceRefusesADestinationDeletedSinceThePlan` |
| The item being replaced stays in its place until the new one is copied whole: a copy that fails or is cancelled leaves it there. | `ReplaceSafetyTests / testACopyThatFailsLeavesTheReplacedFileInPlace`, `testACancelledCopyLeavesTheReplacedFolderInPlace`, `testWithoutATrashAFailedCopyKeepsTheItemTheUserAgreedToDelete` |
| An answer holds only for the folder it was given about: another folder, or a link, put in its place gets nothing. | `HolderIdentityTests / testAMoveWaitingForAnAnswerSendsNothingIntoAFolderPutInItsPlace`, `testNothingGoesThroughALinkPutInTheDestinationsPlace` |
| Two names that are one file on a Mac (case, Unicode forms) are a conflict, never an overwrite. | `DataSafetyTests / testCaseOnlyNameClashIsAConflictNeverAnOverwrite`, `testDecomposedAndPrecomposedNamesClashInsteadOfOverwriting` |
| A folder is never moved into itself, also through a symbolic link. | `OperationEngineTests / testCompositeOrderAndMoveIntoDescendantMutatesNothing`, `FSIdentityTests / testDescendantGuardSeesThroughSymlinksInTheDestination`, `LinkSafetyTests / testMovingAFolderIntoALinkThatPointsInsideItIsRejected` |
| A move to another disk removes the original only after the copy, and never a file that was edited or added meanwhile; Cancel leaves the original whole. | `OperationEngineCrossVolumeTests / testAFileEditedDuringTheMoveStaysWithItsFolder`, `testAFileAddedDuringTheMoveIsNotRemoved`, `testACancelledCrossVolumeMoveLeavesTheOriginalWhole` |
| Delete Permanently deletes only the items you were asked about; one replaced while the question was open stays. | `PermanentDeleteTests / testAnItemReplacedWhileTheQuestionWasOpenIsNotDeleted`, `DeletionCheckTests / testAnItemReplacedMeanwhileIsNotDeletable` |
| On a local disk it checks the whole selection first: when one item may not be deleted, nothing is. | `DeletionPreflightTests / testALockedFileDeepInsideStopsTheDeletionBeforeItStarts`, `testOneBlockedItemKeepsTheOthersOfTheSelectionToo` |
| A shortcut pressed in a dialog never acts on the files behind it. | `WindowUnderSheetTests / testTheMenuBarSeesNoPaneUnderASheet` |
| Undo never removes a file that took the place of the one it recorded. | `UndoStackTests / testUndoOfACopyLeavesAnItemThatReplacedTheCopyAlone` |
| Deleting or replacing a symbolic link leaves the item it points to alone. | `LinkSafetyTests / testDeletingAndTrashingALinkLeaveTheTargetAlone`, `testReplacingADestinationThatIsALinkReplacesOnlyTheLink` |
| A cancelled or interrupted copy leaves no half-written file; the cleanup after a crash removes only the app's own temporary files. | `FileCopierTests / testCancelInsideTheFileStopsAndLeavesNoPartialCopy`, `StagingLedgerTests / testASweepRemovesWhatADeadRunLeftAndForgetsIt`, `testASweepNeverRemovesAnItemWithoutAStagingName` |
| A long random run of file operations, conflicts included, keeps every file, and undoing it restores the tree exactly. | `OperationInvariantTests / testRandomOperationsKeepEveryFileAndUndoExactly` |

## Archives and downloads

A crafted archive cannot write outside its folder, and a download keeps the
mark that makes macOS check it. The one change the app makes to an archive is
to put back a file that you opened from it and changed, once you agreed.

| Protection | Test |
|---|---|
| Entry names that leave the archive's folder (`../`, absolute paths) are refused. | `ArchiveTests / testIndexNormalizesAndRejectsHostilePaths`, `testCraftedZipWithTraversalNamesListsOnlySafeEntries` |
| Symbolic links in an archive are listed, never written to disk. | `ArchiveTests / testZipSymlinksAreListedButNeverExtractedAsFiles` |
| An entry that lies about its size or checksum is refused. | `ArchiveTests / testDeclaredSizeLiesAndBadCRCAreRefused`, `ZipReaderTests / testZip64EntrySizesNearTheLimitListAndRefuseExtraction` |
| A zip size that may have wrapped at 4 GB (written without ZIP64, as the system's own Compress does) may grow past what is listed, but never into the last 1 GB of the startup disk: the extraction stops and what it wrote is removed. | `StartupDiskReserveTests / testGrowthPastTheListedSizeStopsAtTheStartupDisksReserve`, `testGrowthIsCheckedOncePerInterval`, `testAToolIsStoppedOnlyPastItsListedSizeAndAtTheReserve` |
| The system tool that reads 7z, rar and other formats may write only inside its own folder, and nowhere while it lists. | `StartupDiskReserveTests / testTheArchiveToolWritesOnlyInItsFolder`, `ArchiveExtractAllTests / testEveryItemLandsInTheFolderAndNothingElse` |
| Extraction checks the free space before writing, and a failed one leaves nothing behind. | `ArchiveExtractAllTests / testATemporaryExtractionThatWouldNotFitIsRefusedBeforeWriting`, `testAFailedExtractionLeavesTheFolderEmpty`, `SpaceShortfallTests / testAnExtractionThatDoesNotFitMakesNoFolder` |
| Two entries that would be one file on a Mac are refused, and so is a file with the name of a folder. | `ArchiveTests / testEntriesThatWouldShareAFileOnDiskAreRefused`, `ArchiveExtractAllTests / testAFileNamedAsAFolderOfTheArchiveIsRefusedAndNothingIsLeft` |
| Nothing can be created, renamed or deleted inside an archive. | `ArchiveTests / testProviderListsMaterializesAndRefusesMutations` |
| Putting a changed file back leaves every other item as it was: the new archive is built beside the old one and checked before it takes its place. | `ArchiveUpdateFuzzTests / testRandomUpdatesKeepEveryOtherEntry`, `ZipUpdaterTests / testACheckFindsAChangedByte`, `TarUpdaterTests / testACheckFindsAChangedBlock` |
| An update that fails or is cancelled leaves the old archive whole; an archive or an item that another app changed meanwhile is not written. | `ArchiveUpdaterTests / testCancelLeavesTheArchiveAndNoLeftovers`, `testArchiveChangedDuringTheUpdate`, `testAChangedEntryIsRefused` |
| A file is never written unencrypted into an archive with a password, and a signed jar is not changed. | `ArchiveUpdaterTests / testAnEncryptedZipIsRefused`, `testASignedJarIsRefused` |
| A changed copy is kept until you answer, however old it is. | `ArchiveEditStoreTests / testSweepKeepsAChangedCopyHoweverOld` |
| Files taken out of a downloaded archive keep the download's quarantine mark, so Gatekeeper checks an app, a disk image or an installer found inside it. | `ArchiveMaterializerOriginTests / testEverythingTakenFromAMarkedArchiveCarriesItsMark`, `testTheFoldersAboveAnExtractedFileAreMarked` |
| Files downloaded from a WebDAV or S3 server get the same mark, naming the server without the user name or password. | `QuarantineMarkTests / testADownloadsMarkNamesTheServerWithoutCredentials`, `WebDAVTests / testDownloadLandsInTheCacheAndUploadWalksAFolder`, `S3Tests / testDotKeysAreNeverListedAndChildrenStayInTheFolder` |

## Plugins

A plugin is installed turned off, runs only with the files and permissions
you turned it on with, and cannot reach past its sandbox. The rules are in
[PLUGINS.md](../PLUGINS.md), section 4.

| Protection | Test |
|---|---|
| A new plugin is installed turned off; an update asking for more permissions turns off again. | `PluginInstallerTests / testAFolderIsInstalledUnderItsIDAndTurnedOff`, `testAnUpdateAskingForMorePermissionsStartsTurnedOff`, `testAStaleConsentDoesNotTurnOnAFreshInstall`, `testAConsentUnderTheIDInAnotherCaseDoesNotTurnOnAnInstall` |
| A plugin package with a link, a name that leaves its folder, or too many files or bytes is refused. | `PluginInstallerTests / testAZipWithALinkIsRefused`, `ZipUnpackerTests / testNamesThatLeaveTheFolderFailTheUnpack`, `testTheLimitsHoldOnFilesBytesAndDepth` |
| A plugin runs only with the files it was turned on with: changed files turn it off until you turn it on again; files are checked before every start. | `PluginConsentTests / testChangedFilesTurnThePluginOffUntilItIsTurnedOnAgain`, `testFilesSwappedAfterTheScanDoNotStartARuntime`, `ProcessPluginRuntimeTests / testARelaunchRunsOnlyTheConsentedFiles` |
| Your consents cannot be forged: they are signed with a key kept in the Keychain, in a file no plugin may write. | `PluginConsentTests / testAConsentFileWrittenWithoutTheKeyEnablesNothing`, `testASignatureCoversEveryConsent`, `testConsentsLiveInAFileNoPluginMayWrite` |
| A process plugin, and every tool it starts, writes only to its own folders. | `PluginSeatbeltTests / testWritesStayInsideTheDataAndTemporaryFolders`, `SandboxedToolTests / testAShellWritesOnlyToThePluginsOwnFolders`, `ProcessPluginRuntimeTests / testConfinedPluginReadsTheSelectionButWritesOnlyItsOwnFolders` |
| It cannot read other plugins' data or the private areas of your home folder. | `PluginSeatbeltTests / testOtherPluginsFoldersAreUnreadable`, `testPrivateHomeAreasAreUnreadableOtherReadsStayOpen` |
| It reaches the network only with the `network.client` permission. | `PluginSeatbeltTests / testNetworkNeedsTheNetworkClientPermission`, `SandboxedToolTests / testSpawnedToolsNeedNetworkClientToConnect` |
| The clipboard, the Keychain, preferences and launchd are out of its reach. | `PluginSeatbeltTests / testClipboardKeychainAndLaunchdServicesAreOutOfReach`, `testPreferencesCannotBeWrittenThroughTheSystemService` |
| Without the sandbox, nothing runs. | `ProcessPluginRuntimeTests / testMissingSandboxLauncherFailsClosed`, `SandboxedToolTests / testSpawnFailsClosedWithoutTheLauncher` |
| A hung or crashing plugin cannot freeze the app; it is stopped and, after repeated failures, turned off. | `ProcessPluginRuntimeTests / testTimeoutTerminatesStrikesAndAutoDisablesWithoutHangingTheHost`, `testAWorkerThatCrashesCostsAStrikeAndThreeDisableIt`, `PluginCallGateTests / testAHungCommandCostsOneStrikeAndTheCallBehindItNeverRuns` |
| A plugin's notice shows after the label "Plugin" and the plugin's name, which the app adds: whatever its text says, it cannot pass for the app's own. | `JSPluginRuntimeTests / testANoticeCarriesTheManifestsNameWhateverItsTitleSays`, `WindowNoticesTests / testAPluginsNoticeOpensWithTheAppsLabelNamingThePlugin`, `testAPluginsNameAndTextCannotReorderTheLabel` |
| Floods and malformed messages from a plugin are cut off. | `SandboxedToolTests / testAFloodOfOutputIsCappedAndTheToolStopped`, `PluginRPCTests / testHostileNumbersAndOversizedFramesAreRejected`, `testDeeplyNestedFramesAreRefusedBeforeDecoding` |
| A manifest that asks for unknown permissions, or names paths or flags in them, is refused. | `PluginManifestTests / testUnknownPermissionFlagsManifestIncompatible`, `testPermissionGrammarRejectsPathsFlagsAndNonsense` |

## Servers and passwords

| Protection | Test |
|---|---|
| Passwords are kept in the Keychain; removing a server removes its password. | `RemoteServersTests / testServersRoundTripWithTheirSecretsAndRemovalForgetsBoth` |
| A WebDAV password goes only to the host, port and scheme it was entered for; a redirect to another server, or from https to http, is not followed. | `WebDAVTests / testThePasswordGoesOnlyToTheHostPortAndSchemeAsked`, `testRedirectsStayOnTheServerAndNeverDowngrade`, `testARedirectToAnotherHostFailsTheCallAndSendsNothingThere` |
| S3 requests follow no redirect: the signature covers the host, so nothing, an upload's body included, goes where the server points. | `S3Tests / testARedirectIsNeverFollowedAndNothingGoesToTheOtherHost` |
| An upload never replaces a file that appeared on the server meanwhile; a move stops before any delete when its source changed. | `WebDAVCreateOnlyTests / testAPutAsksTheServerNotToReplaceAndA412IsReported`, `S3ConditionsTests / testAKeyThatAppearedSinceTheListingIsNeverReplaced`, `testASourceChangedBeforeItsCopyStopsTheMoveBeforeAnyDelete` |
| A hostile server listing is bounded in size, depth and count, and its names cannot leave the download folder. | `WebDAVTests / testHostileMultistatusIsBounded`, `testAFolderDownloadIsBoundedInDepthCountAndCycles`, `S3Tests / testAListingWhoseTokenNeverAdvancesStops`, `testDotKeysAreNeverListedAndChildrenStayInTheFolder` |
| The top folder of a WebDAV server and an S3 bucket are never deleted, renamed or moved; a folder on S3 is changed only when every key the server lists lies inside it. | `RemoteScopeTests / testTheFolderAServerOpensAtIsNeverDeletedRenamedOrMoved`, `testTheBucketItselfIsNeverDeletedRenamedOrMoved`, `testAServiceThatIgnoresThePrefixLosesNothingOutsideTheFolder` |
| A change that the server made only in part is reported as a failure. | `WebDAVTests / testA207AnswerToAFolderChangeIsAFailureThatNamesTheMember`, `S3Tests / testAMultipartUploadWhoseEndFailedInsideA200IsNotAnUpload` |

## AI assistants and scripts

AI assistants connect through the Model Context Protocol helper and can only
look and navigate: see what is selected, open folders, arrange tabs. No tool
reads a file's contents, or writes, moves, renames or deletes anything.
No tool lists a folder either, but an assistant can learn whether an item
it names exists: showing or selecting it fails when it does not.

| Protection | Test |
|---|---|
| Assistants are off until you turn them on; a damaged setting keeps them out. | `AutomationAccessStoreTests / testOffUntilTurnedOnAndTheChoiceIsKept`, `testADamagedOrOversizedFileKeepsAssistantsOut`, `AutomationToolsTests / testTheEndpointRefusesEverythingWhileAssistantsAreOff` |
| The tools name items but never return their contents. | `AutomationToolsTests / testTheSelectionNamesItemsButNeverTheirContents`, `MCPServerTests / testToolsListDescribesEveryToolWithAClosedSchema` |
| Malformed, oversized or deeply nested requests are refused before they reach the app, and the app checks each request again. | `MCPServerTests / testBadArgumentsNeverReachTheApp`, `testDeeplyNestedInputIsRefusedBeforeDecoding`, `MCPLineReaderTests / testAnEndlessLineIsDroppedAsItGrowsAndTheStreamRecovers`, `AutomationRequestTests / testHostileArgumentsAreRefused`, `AutomationToolsTests / testTheEndpointChecksTheRequestAgain` |

The switch for AI assistants covers the assistants' connection (MCP) only.
AppleScript is governed by macOS: a program can script Ocelot only after
you allow it under Privacy & Security ▸ Automation, as with any scriptable
app, and the switch does not apply to it. A program you allowed can list
the items of any folder Ocelot can read, never a file's contents. The
AppleScript dictionary has no command that changes, moves or deletes files.

## Names and other apps

| Protection | Test |
|---|---|
| A file name with control characters or a text-direction override cannot disguise itself (`invoice‮fdp.app` shows as what it is). | `NameDirectionTests / testNamesWithADirectionOverrideAreMarkedAndOthersAreNot`, `testControlCharactersInANameAreShownAsSymbols` |
| A regular expression in Batch Rename that searches for minutes never freezes the app: the preview is made in the background, and the next change or Cancel stops it. | `BatchRenameTests / testAPatternThatBacktracksLeavesTheSheetLiveUntilTheNextChange`, `testAClosedSheetPlansNothingMore`, `BatchRenamePlannerTests / testCancellingStopsAPatternThatBacktracks` |
| A drag from another app cannot pass for one from Ocelot itself. | `DragDropTests / testOnlyThisProcessesPayloadIsInternal`, `testAForeignProviderOfThePrivateTypeIsNotAnInternalDrop` |
| The `ocelot` command-line tool installs only its own file and never replaces another one. | `CommandLineToolTests / testInstallWritesAnExecutableUpdatesItsOwnFileAndLeavesOthersAlone`, `testOnlyBundleIDCharactersReachTheScript` |

## Updates

The app replaces itself only with a version its developer published.

| Protection | Test |
|---|---|
| The update information is accepted only with the developer's signature over exactly its bytes; a changed, foreign-signed, oversized or garbage file is refused before a field of it is used. | `UpdateFeedTests / testAChangedPayloadIsRefused`, `testAFeedSignedWithAnotherKeyIsRefused`, `testASignatureOfTheWrongLengthIsRefused`, `testAFileOverTheLimitIsRefusedBeforeItIsParsed`, `testGarbageIsNotAFeed` |
| An older or equal version is never offered, even when signed. | `UpdatePipelineTests / testAnOlderVersionIsNeverOfferedEvenWhenSigned`, `testTheSameVersionIsNotAnUpdate` |
| Update information for another app, another edition or a newer format is refused. | `UpdateFeedTests / testAFeedForAnotherAppEditionOrFormatIsRefused` |
| Nothing is asked of, or followed to, an address outside the app's site. | `UpdateFeedTests / testAnArchiveOutsideTheSiteIsRefusedEvenWhenSigned`, `UpdateTransportTests / testAnAddressOutsideTheSiteIsNeverAsked`, `testARedirectLeavingTheSiteIsNotFollowed` |
| The download must be exactly the file the signed information describes: a truncated, overlong or changed one is refused and removed. | `UpdateTransportTests / testADownloadCutShortIsRefusedAndRemoved`, `testADownloadLongerThanAnnouncedIsRefusedAndRemoved`, `UpdatePipelineTests / testAnArchiveThatIsNotTheSignedOneIsRefused` |
| The archive must hold this app in the announced version and nothing else; a link in the app's place is refused. | `UpdatePackageTests / testAnArchiveWithAnythingBesideTheAppIsRefused`, `testALinkNamedLikeAnAppIsRefused`, `UpdatePipelineTests / testAnArchiveHoldingAnotherVersionThanAnnouncedIsRefused`, `testAnArchiveHoldingAnotherAppIsRefused` |
| The new app must carry a valid code signature of the developer who signed the running copy, with Apple's notarization; a file changed or added after signing fails it. Checked again right before the app is replaced. | `UpdatePipelineTests / testAnAppSignedByAnotherDeveloperIsRefused`, `testASignatureThatNoLongerHoldsStopsTheInstall`, `testAnAppChangedWhileItWaitedIsNotInstalled`, `SystemCodeSignatureTests / testAFileChangedAfterSigningIsRefused`, `testAFileAddedAfterSigningIsRefused`, `UpdateModelTests / testAReleaseBuildRefusesAnAppWithoutTheDevelopersSignature` |
| Where an administrator's password is needed, the new app is checked again after it, in a folder only root can open: an app changed while the password was typed is refused. | `AdministratorExchangeTests / testAnAppChangedWhileThePasswordWasTypedIsRefused`, `testTheNewAppGetsTheOwnerOfTheOldOneAndNoSpecialPermissions` |
| A copy not signed by the developer never installs an update and never checks by itself. | `UpdatePipelineTests / testACopyNotSignedByTheDeveloperDoesNotInstall`, `UpdateModelTests / testACopyBuiltFromSourceNeverAsksByItself` |
| A failed or cancelled update changes nothing and leaves no download behind; the app is not replaced while files are being copied. | `UpdateModelTests / testCancellingMidDownloadReturnsToTheOfferAndLeavesNothingBehind`, `testADownloadThatFailsVerificationEndsInAMessageNotAnInstall`, `testRunningFileOperationsHoldTheInstallUntilTheUserAsksAgain`, `UpdatePackageTests / testAFailedExchangeLeavesTheInstalledAppAsItWas` |
| The update check tells the site the versions of the app and of macOS and who signed the copy (a Team ID, the same in every official copy), and nothing else. | `UpdateTransportTests / testTheRequestSaysOnlyTheAppAndSystemVersions`, `UpdatePipelineTests / testTheCheckSendsWhoSignedTheRunningCopy`, `UpdateModelTests / testWithTheSwitchOffNothingIsAsked` |
| A copy someone else built and signed stops asking getocelot.app for updates once the site says it publishes none for it. | `UpdateTransportTests / testTheSitesRefusalOfAnotherBuildIsNamedAsSuch`, `UpdateModelTests / testACopyTheSiteDoesNotPublishForStopsAskingAfterItsAnswer` |

## Privacy

The app has no analytics. By itself it makes one request: the daily check
for a new version, described above and switched off in Settings; every
other connection goes to the servers and shares you name. This is checked
in the source rather than by a test: the only code that opens connections
is the updater in `Sources/Engine/Update`, the WebDAV and S3 clients in
`Sources/Engine/Remote`, and macOS itself when it mounts a share you asked
for.

## How the code is reviewed

- **Rules for every change.** Every input that comes from outside the app
  (files, archives, plugins, server replies, the pasteboard, scripts) is
  checked and size-limited before use; plugin permissions are checked first
  in every call; a fix lands with the test that would have caught the
  problem. The rules are in [CLAUDE.md](../CLAUDE.md).
- **Whole-code reviews.** Before the first public release the code was
  reviewed for security and data safety on 2026-10-18, 2026-10-25 and
  2026-10-26, and the code changed since then again on 2026-12-12, by two
  independent reads. The changes of version 0.3.0 were reviewed on
  2026-12-27. Problems found are fixed with a test, as in the tables above.
- **Release builds** are signed with the hardened runtime and carry no
  debugging entitlement; the release script checks both and refuses a build
  that fails. Apple notarizes every release: an automated malware scan, not
  a review of the code.

These are the project's own reviews, not an independent audit.

## Checking it yourself

Everything above is in the public source. With Xcode installed:

```bash
make test
```

runs the whole suite. One class, for example the archive tests:

```bash
xcodebuild test -project Ocelot.xcodeproj -scheme Ocelot -only-testing:OcelotTests/ArchiveTests
```

Generate the project with `make gen` first. See [CONTRIBUTING.md](../CONTRIBUTING.md)
for the requirements.
