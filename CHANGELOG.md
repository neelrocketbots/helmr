# Changelog

## [0.5.0](https://github.com/neelrocketbots/helmr/compare/v0.4.0...v0.5.0) (2026-12-02)


### Features

* a minotaur menu bar icon ([f79b24c](https://github.com/neelrocketbots/helmr/commit/f79b24c1bf820453f1ecc80a90c3e223d422952a))
* a ship's wheel for the app and menu bar icons ([8091183](https://github.com/neelrocketbots/helmr/commit/80911835946c0797db7254f29d6d8495e1f8b830))
* a Taurus menu bar icon and logo ([9ebdf0c](https://github.com/neelrocketbots/helmr/commit/9ebdf0c88ef2e211554ec5a58639258948720896))
* add a benchmark for the idle budgets ([6030eaa](https://github.com/neelrocketbots/helmr/commit/6030eaa005fe6a2b0ca6883a374071eb7a4725fc))
* add a gallery of every panel state ([fd5440b](https://github.com/neelrocketbots/helmr/commit/fd5440ba5981b98099a6fd11fe657289fa7d32cb))
* add command runner and launch agent service ([c20c815](https://github.com/neelrocketbots/helmr/commit/c20c815654aeb8a5acc4f1938725d651af55eb27))
* add ETag transport, account client, job links ([8a7a7a4](https://github.com/neelrocketbots/helmr/commit/8a7a7a4d11675a2ec1b6759fa4cc32ff7e17b77f))
* add GitHub client for runners and releases ([4b32b70](https://github.com/neelrocketbots/helmr/commit/4b32b70868df4648ea5ef90e0f7cd3783461bc91))
* add the app icon ([6ecd029](https://github.com/neelrocketbots/helmr/commit/6ecd0291111b47d9c8b04fed590d4cf68dd40d18))
* add the app model ([8a3d8ca](https://github.com/neelrocketbots/helmr/commit/8a3d8ca0e7532bcb61c3e9f1981040d33260dea9))
* add the release script ([ed85272](https://github.com/neelrocketbots/helmr/commit/ed85272abd733e434902ea7b7a2a1c1978f7e826))
* add the runner setup flow ([a36ed64](https://github.com/neelrocketbots/helmr/commit/a36ed646f5249e81f4b29c02f82c46186da7ab1b))
* add the setup model ([70909e1](https://github.com/neelrocketbots/helmr/commit/70909e1624caaecdf89b1753def28f849e47c692))
* build launch agent plist without SessionCreate ([3b65d9a](https://github.com/neelrocketbots/helmr/commit/3b65d9a758972efbdd21d60e3a7a712de2711dd0))
* carry job start time and duration in the fleet ([13267f7](https://github.com/neelrocketbots/helmr/commit/13267f741678fdb53e6a4df656fd0d8a5fe24213))
* carry runner facts, never remove a foreign agent ([a22de68](https://github.com/neelrocketbots/helmr/commit/a22de68fdcc01f1cba757b9c33d67d78293e83e9))
* cleaner menu bar panel ([34f8094](https://github.com/neelrocketbots/helmr/commit/34f80940579d845c63f0847d4f2e1c889bb551f2))
* download, verify and unpack the runner ([88d7c15](https://github.com/neelrocketbots/helmr/commit/88d7c1525e8f52c9a9be90df4764bbf80868e7f2))
* draw the panel's list and runner page ([03a718f](https://github.com/neelrocketbots/helmr/commit/03a718f8e63d22d944cccf61a1c500d379ddc730))
* draw the setup and settings windows ([b25c745](https://github.com/neelrocketbots/helmr/commit/b25c7450d1aaeeb7088a37fcdbe8e3aa8be37cc7))
* keep a short history per runner ([6982ef1](https://github.com/neelrocketbots/helmr/commit/6982ef14b34eced8961c7e31501ce27675105135))
* keep the Mac awake for queued or running jobs ([a68dd59](https://github.com/neelrocketbots/helmr/commit/a68dd59b8fe6e0c3be678dedd3a06bb689391bca))
* read job, update and lost-registration log lines ([93ecbaf](https://github.com/neelrocketbots/helmr/commit/93ecbaf17efbc13055fddc4b5043cd7ac68717a8))
* read the GitHub token from gh or the Keychain ([c2c2036](https://github.com/neelrocketbots/helmr/commit/c2c203686782f411c80c40ec1f88c4a0550131c0))
* register the runner through config.sh ([f116362](https://github.com/neelrocketbots/helmr/commit/f116362f4d3333fea5085b023a187334ca842bc8))
* release signed ad hoc without a Developer ID ([a49cd24](https://github.com/neelrocketbots/helmr/commit/a49cd2430988490ed756b57648acaa8cdcfaebc4))
* release without notarization for now ([3b6b871](https://github.com/neelrocketbots/helmr/commit/3b6b8710cc80b5ba13639965d06304144e3977e7))
* report why a runner needs you, with details ([daa79cd](https://github.com/neelrocketbots/helmr/commit/daa79cd52a770b537613e347acd2c0db63cd372a))
* resolve runner state from launchd, log, GitHub ([0255555](https://github.com/neelrocketbots/helmr/commit/02555555a1f873bed1239a845811318afde47d5c))
* retry setup and report what it left ([f80559c](https://github.com/neelrocketbots/helmr/commit/f80559c791380924153b9ed15502ceec5b154e6d))
* run several runners as one fleet ([3021363](https://github.com/neelrocketbots/helmr/commit/30213636d989ae38d4728b76a0f04be0f525f238))
* say when only GitHub lists a runner offline ([a4e9a78](https://github.com/neelrocketbots/helmr/commit/a4e9a78e10b90993cec173acfbc8694b1b5735de))
* scaffold app, core package, runner config ([21f4ab8](https://github.com/neelrocketbots/helmr/commit/21f4ab8b9d52e95ee7cf22e378918de00718f554))
* separate the panel with space, not lines ([e561697](https://github.com/neelrocketbots/helmr/commit/e5616973851fd0b681b2a901872637462a03751d))
* show the last log problem in Details ([8caadd5](https://github.com/neelrocketbots/helmr/commit/8caadd5e0ef0e1a5f4645f802a325214c60de9d3))
* store the token in Keychain, settings in defaults ([6f7e235](https://github.com/neelrocketbots/helmr/commit/6f7e2358f583863fad00473cda78a22f798ce026))
* supervise the runner and re-register it ([06bacf0](https://github.com/neelrocketbots/helmr/commit/06bacf03a5b55fc25837b01e53d51589a2f9dfa7))
* switch credentials behind one transport ([63b9520](https://github.com/neelrocketbots/helmr/commit/63b952028fdecf69363b37428450cae0ac5c7cad))
* turn runner state into a plain answer ([c156ff7](https://github.com/neelrocketbots/helmr/commit/c156ff7aeddd80e9fbd0ed26570db1aff9d088df))
* update Helmr with Sparkle ([0cbebb1](https://github.com/neelrocketbots/helmr/commit/0cbebb1c9c7883554beab789ca4da07300b22c53))
* watch processes, files and the log tail ([44fc208](https://github.com/neelrocketbots/helmr/commit/44fc208e4b0b83d296b92edbe16b5334bea84a62))
* wire the menu bar icon, panel and windows ([d0d1010](https://github.com/neelrocketbots/helmr/commit/d0d101079a776e8411cfd7a07290b4c951e58f20))
* word times, details and notifications ([2b5d6b4](https://github.com/neelrocketbots/helmr/commit/2b5d6b485f424056901cbfbf9f0611fb22428fc6))


### Bug Fixes

* a failed Remove leaves the runner paused ([608423c](https://github.com/neelrocketbots/helmr/commit/608423c6683474d81efc3021ba7a36db3285a94f))
* account line and a final login switch ([55c13bb](https://github.com/neelrocketbots/helmr/commit/55c13bbee31589f9d2d2d1da7a2bc380816299bb))
* account line, logs link, modal remove ([9960c2d](https://github.com/neelrocketbots/helmr/commit/9960c2d5ece5c1f3635c9f93c475107a824e8980))
* activate for the panel, open setup at once ([3a5e911](https://github.com/neelrocketbots/helmr/commit/3a5e9110869f709696b221dcd608ffb77138b22b))
* ask GitHub at once when a runner dies ([1e0a356](https://github.com/neelrocketbots/helmr/commit/1e0a356055fca7e9233502243607ad1c69662536))
* bench deletes only its own home ([aa0e9b4](https://github.com/neelrocketbots/helmr/commit/aa0e9b474306bb7f6e07d1eff9f0169333695b12))
* check sign-in first and open at login ([cb29eab](https://github.com/neelrocketbots/helmr/commit/cb29eab64b93a8b83b2e8a1b7759c80eeb24be74))
* clear attention on a removed supervisor ([5d8297e](https://github.com/neelrocketbots/helmr/commit/5d8297e7ceeae506c2eec2681a19eba8d1f651f8))
* closable details, separate log links ([46e8e5a](https://github.com/neelrocketbots/helmr/commit/46e8e5a4b0d5ffd67d1dfb22811e0fe89c55e288))
* details text one size; README removal ([5d7f97c](https://github.com/neelrocketbots/helmr/commit/5d7f97ccee9cce7d6dd83898d94bbf18048d10c3))
* do not trust online for an exited runner ([c01b344](https://github.com/neelrocketbots/helmr/commit/c01b344b21cc460fa3dd79c0b76945df8f4c7bb3))
* finish Remove safely; warn rightly ([f51cefc](https://github.com/neelrocketbots/helmr/commit/f51cefc64a71f4ab2abbd368656616a235fda316))
* install runsvc.sh as GitHub's svc.sh does ([5c1fe0e](https://github.com/neelrocketbots/helmr/commit/5c1fe0ea391e2c1c1e45a3206e45053d7b791253))
* keep a running setup on Sign In ([a824077](https://github.com/neelrocketbots/helmr/commit/a82407720b4247701c1bf559f6da495395ea688a))
* keep a stopped runner stopped after login ([5784635](https://github.com/neelrocketbots/helmr/commit/5784635fe47e98f737e6e6f6a0a5ac10a624d02c))
* keep paused and removed runners inert ([5f6e02e](https://github.com/neelrocketbots/helmr/commit/5f6e02e043c517a92d960b5ffefe89b4340c8dd6))
* keep the gallery to Debug builds ([20109b3](https://github.com/neelrocketbots/helmr/commit/20109b34d36fcbeba89aaf0e30d73a6027b55324))
* keep the old token if a save fails ([d031ff9](https://github.com/neelrocketbots/helmr/commit/d031ff94a981c01eebade489dc1ba1fc775cfd4b))
* let a rejected repair retry after sign-in ([557e312](https://github.com/neelrocketbots/helmr/commit/557e312dd1f62abff4814a3dc8989de785a3dd36))
* let the last of Start and Stop win ([3dbfd23](https://github.com/neelrocketbots/helmr/commit/3dbfd2331733be6fd7c7599f173de7f00b127e87))
* make the settings window compact ([4a9e8a8](https://github.com/neelrocketbots/helmr/commit/4a9e8a8283adf3df92b545ba87b5bd1bdfbd29b7))
* never call GitHub without a token ([e4e54cd](https://github.com/neelrocketbots/helmr/commit/e4e54cd8c760ccad2aa768f663b7a50a5dfb48f6))
* never replace a runner on GitHub ([31586b7](https://github.com/neelrocketbots/helmr/commit/31586b78c4a29764513d6ea8afdfabe22617c1f0))
* never take over a runner Helmr did not make ([1511f0c](https://github.com/neelrocketbots/helmr/commit/1511f0caa22bd82c3b16e7df9b38c3d3de70cc99))
* offer open at login until it is on ([02fc366](https://github.com/neelrocketbots/helmr/commit/02fc3662e305251378a42cafa10da2b407554a2a))
* offer Start only when no process runs ([aa22205](https://github.com/neelrocketbots/helmr/commit/aa22205631253dab6c5ab95b5066e597730c00f9))
* re-register only Helmr's own runner ([2f47779](https://github.com/neelrocketbots/helmr/commit/2f4777936d386b80fcca015616a64617e70c4044))
* refresh Details when a log error appears ([b022f0b](https://github.com/neelrocketbots/helmr/commit/b022f0b075b40705f801465743618d365ef8bb0d))
* repair only Helmr's own launch agent plist ([8619d86](https://github.com/neelrocketbots/helmr/commit/8619d86eda5670725fb2f7515ac2c23e0f8a07a7))
* restart an exited runner on Start ([e693602](https://github.com/neelrocketbots/helmr/commit/e6936020e519d257c506dbc32dbae7b6566e5dfb))
* say Not signed in when no credential ([9c336fc](https://github.com/neelrocketbots/helmr/commit/9c336fcc7ddc3c715eb5322d2b14c8f2fc4060dd))
* say when GitHub lists the name after setup ([4eb5e1e](https://github.com/neelrocketbots/helmr/commit/4eb5e1e2716ec3e3b37d8934c5d5d552772feb62))
* show why notarization failed ([cd47cd1](https://github.com/neelrocketbots/helmr/commit/cd47cd1989e51dfb7231afe35dc80a66faefae8f))
* size hosted windows in whole points ([81a3107](https://github.com/neelrocketbots/helmr/commit/81a3107002e510598aaeaa4b6caccd94c9eabba1))
* stop own runner always, refresh its version ([81cbe93](https://github.com/neelrocketbots/helmr/commit/81cbe932fbc783dcef3d4eecef36db25469c5689))
* time keep-awake, wake and notifications ([c01a65f](https://github.com/neelrocketbots/helmr/commit/c01a65f5eb367591c4ebe77e86a5dcbe5172c7f1))
* treat a non-positive pid as already gone ([4ff853a](https://github.com/neelrocketbots/helmr/commit/4ff853ab30b2f76e332c26222213e929e335475a))
* undo only Helmr's own registration ([695038f](https://github.com/neelrocketbots/helmr/commit/695038f0e640adc486a5c00da3a514412b11aa12))
* word a refused agent as Helmr's ([f891ce3](https://github.com/neelrocketbots/helmr/commit/f891ce3a9bb75fdc5a5ec6a39078e7a902b85377))


### Documentation

* add README and MIT licence ([ecdd373](https://github.com/neelrocketbots/helmr/commit/ecdd373a5c24d2616110355e3266a04f27b99a25))
* add removal steps to the README ([c00a2b7](https://github.com/neelrocketbots/helmr/commit/c00a2b7e875a5f0f2adf84b7f038c9a812876e3c))
* add screenshots to the README ([e50b79f](https://github.com/neelrocketbots/helmr/commit/e50b79fa4163064ccc8c21820b7101dc1e60a0f3))
* document running and viewing the app ([d62ca3d](https://github.com/neelrocketbots/helmr/commit/d62ca3d36ff7c377c3b6ae96ea52d5ac15f4caf9))
* document the Keychain test ([30749d4](https://github.com/neelrocketbots/helmr/commit/30749d44ba96b98233074403694b879f80e5c4b3))
* explain how to update Helmr ([140c04e](https://github.com/neelrocketbots/helmr/commit/140c04ec7bc321d4b5e3824b0d8f8d24ffeebacd))
* fix screenshot alt text and times ([f781d15](https://github.com/neelrocketbots/helmr/commit/f781d15a40d15e16a6c35a0f0d4d51d1cb65161f))
* leave tag creation open for Release Please ([5269f85](https://github.com/neelrocketbots/helmr/commit/5269f85bd0a36904d05cf8c242cc990b9f1547ba))
* README screenshots of the new panel ([e406159](https://github.com/neelrocketbots/helmr/commit/e4061599ba2c15bda5f019eea86c9a59d544dd4d))
* reorder the owner release steps ([aae0597](https://github.com/neelrocketbots/helmr/commit/aae0597a27e1a329029b4cc0d2c138ac6e7af163))
* require Xcode with Swift 6.2 ([c358067](https://github.com/neelrocketbots/helmr/commit/c35806784cfad1d504952d6a60b81522a0a34f38))
* shorter install and update instructions ([dd757fa](https://github.com/neelrocketbots/helmr/commit/dd757fa4aa6b65590d2f02f4011de941cf8df8d2))
* show only dark screenshots in the README ([e4c651e](https://github.com/neelrocketbots/helmr/commit/e4c651ed071fab15ac64089627774c40eac8ab25))

## [0.4.0](https://github.com/neelrocketbots/helmr/compare/v0.3.0...v0.4.0) (2026-12-02)


### Features

* cleaner menu bar panel ([03b3c3e](https://github.com/neelrocketbots/helmr/commit/03b3c3e766a6838b4069925b2bb09f2bacbceef8))
* separate the panel with space, not lines ([58b877d](https://github.com/neelrocketbots/helmr/commit/58b877d0ab544426cf644d74c6bf81be82f1699b))


### Documentation

* README screenshots of the new panel ([bd1a72e](https://github.com/neelrocketbots/helmr/commit/bd1a72e96e1bc6e0a09b9c0386f869aeba443b26))
* shorter install and update instructions ([f35b138](https://github.com/neelrocketbots/helmr/commit/f35b1380632174034847642411f30d52f917ce76))

## [0.3.0](https://github.com/neelrocketbots/helmr/compare/v0.2.0...v0.3.0) (2026-12-02)


### Features

* update Helmr with Sparkle ([f4b16aa](https://github.com/neelrocketbots/helmr/commit/f4b16aaa5e81399b3b7bf49c1c36441b02dc0392))

## [0.2.0](https://github.com/neelrocketbots/helmr/compare/v0.1.2...v0.2.0) (2026-12-02)


### Features

* say when only GitHub lists a runner offline ([a4e9a78](https://github.com/neelrocketbots/helmr/commit/a4e9a78e10b90993cec173acfbc8694b1b5735de))

## [0.1.2](https://github.com/neelrocketbots/helmr/compare/v0.1.1...v0.1.2) (2026-12-01)


### Documentation

* leave tag creation open for Release Please ([5269f85](https://github.com/neelrocketbots/helmr/commit/5269f85bd0a36904d05cf8c242cc990b9f1547ba))
