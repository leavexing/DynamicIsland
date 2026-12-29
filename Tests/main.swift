import AppKit

_ = NSApplication.shared
AudioSpectrumTap.testFrequencyResponse()
PlayerTests.selection()
PlayerTests.recognition()
PlayerTests.monitor()
PlayerBarReaderTests.run()
NowPlayingService.testPlaybackHandoff()
NowPlayingService.testKuGou()
IslandController.testExternalPlayerUI()
IslandController.testKuGouTiming()
IslandController.testButtonEvents()
PlayerTests.testUnlistedKuGou()
NowPlayingService.testKuGouRecovery()
NowPlayingService.testIdleClientAndLastSong()
NowPlayingService.testAllClients()
IslandController.testFourPlayerRows()

SessionTests.run()

KuGouSpectrumTests.run()

IslandController.testRetainedCard()

IslandController.testScrubbing()
