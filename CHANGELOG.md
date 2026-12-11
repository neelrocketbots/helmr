# Changelog

## [0.10.0](https://github.com/neelrocketbots/helmr/compare/v0.9.2...v0.10.0) (2026-12-11)


### Features

* choose the work folder size limit in Settings ([cd9205c](https://github.com/neelrocketbots/helmr/commit/cd9205ce1accbbc77e41c7f707f21edb6250cecb))
* clean a runner's work folder between jobs past a size limit ([215792d](https://github.com/neelrocketbots/helmr/commit/215792de790e4ed211f98ba369587b58daaa9161))
* clean a runner's work folder between jobs past a size limit ([80ad5a5](https://github.com/neelrocketbots/helmr/commit/80ad5a51c8df8ec122362932e325c54fb9edaa24))
* measure and move aside a runner's work folder ([bc0b393](https://github.com/neelrocketbots/helmr/commit/bc0b393103c0210646d47f1b266c4e99a44d5db8))


### Bug Fixes

* check the runner's log again just before a cleanup stops it ([042a6df](https://github.com/neelrocketbots/helmr/commit/042a6df98017ae783cccca6b13a751d58bdd36ce))
* never clean a runner's work folder while its log shows a job ([5ae6ad0](https://github.com/neelrocketbots/helmr/commit/5ae6ad00336e647a46a974a78dc529cad6163888))

## [0.9.2](https://github.com/neelrocketbots/helmr/compare/v0.9.1...v0.9.2) (2026-12-10)


### Bug Fixes

* start runners through a signed launcher ([39393a6](https://github.com/neelrocketbots/helmr/commit/39393a69191111321599c8f3ec2b398669b676f7))

## [0.9.1](https://github.com/neelrocketbots/helmr/compare/v0.9.0...v0.9.1) (2026-12-10)


### Bug Fixes

* list runner launch agents under Helmr in Login Items ([feadec6](https://github.com/neelrocketbots/helmr/commit/feadec65ea82926aa257fa4729110e3e12d5dd72))

## [0.9.0](https://github.com/neelrocketbots/helmr/compare/v0.8.0...v0.9.0) (2026-12-10)


### Features

* support Kiri as an isolated runner engine ([f68175c](https://github.com/neelrocketbots/helmr/commit/f68175c6b3bc5392ee77471eec4a83f556e89aa9))


### Bug Fixes

* build Kiri images with the classic builder ([34209aa](https://github.com/neelrocketbots/helmr/commit/34209aa27132d6f55cc2c17dc97a287b179bde25))
* read Kiri's capacity from its status JSON ([bf0511f](https://github.com/neelrocketbots/helmr/commit/bf0511fee585fdcb7fc28cac20867623aacdd260))

## [0.8.0](https://github.com/neelrocketbots/helmr/compare/v0.7.0...v0.8.0) (2026-12-06)


### Features

* copy the runner's output to a console file inside the container ([d7a4469](https://github.com/neelrocketbots/helmr/commit/d7a4469cb4c1da7fc68282b0b32dd26533da66f1))
* **core:** add the container engine interface and its fake ([f1831d6](https://github.com/neelrocketbots/helmr/commit/f1831d69843c74dc6d81fc47c6f3f79f9e9bce08))
* **core:** add the isolated runner kind and its settings ([23e53dd](https://github.com/neelrocketbots/helmr/commit/23e53ddda58df505c7c7111720feaf0e64bf67a0))
* **core:** ask GitHub for just-in-time runners, Linux releases and the fork approval policy ([efcd4f1](https://github.com/neelrocketbots/helmr/commit/efcd4f1a05e83f5fa9736b902b11f16848bd612c))
* **core:** build the runner image from a bundled Containerfile ([6f4c502](https://github.com/neelrocketbots/helmr/commit/6f4c5027843488c6600a68832433366263aaa33b))
* **core:** detach isolated runners' engine CLIs on quit ([2c27746](https://github.com/neelrocketbots/helmr/commit/2c27746534c16f87b9037f1316a18eeeab561a37))
* **core:** drive Apple container ([8fc8045](https://github.com/neelrocketbots/helmr/commit/8fc8045137d341c4b366611c02e8d64f7d14fd42))
* **core:** drive Docker Desktop, OrbStack and Colima through one Docker engine ([8b76e2a](https://github.com/neelrocketbots/helmr/commit/8b76e2a87c8d421eb00d5f1fffc2d14692380cf6))
* **core:** find the engines on this Mac ([04ac352](https://github.com/neelrocketbots/helmr/commit/04ac35291043d9e0cca78d22d26671ccf5c9eb56))
* **core:** run isolated runners in the fleet ([d9b8ac3](https://github.com/neelrocketbots/helmr/commit/d9b8ac32d6090c2107f4721dc40997ce46d71f06))
* **core:** set up an isolated runner ([8b567da](https://github.com/neelrocketbots/helmr/commit/8b567da99db73352e33fb1837f99357a2ed36ab1))
* **core:** states, answers and details for isolated runners ([26715d0](https://github.com/neelrocketbots/helmr/commit/26715d018a507a7e7955102d3ad6e18054134841))
* **core:** supervise isolated runners, one fresh container per job ([475cff3](https://github.com/neelrocketbots/helmr/commit/475cff30e791001ca097ac44d9a914419d860055))
* isolated runners in the core ([2f00017](https://github.com/neelrocketbots/helmr/commit/2f00017891ff12cd9ccc02744cee4c821384e759))
* set up and show isolated runners ([b876278](https://github.com/neelrocketbots/helmr/commit/b876278e78df4563605c0767fcae497b35138645))
* show the runner image build's progress ([274d40d](https://github.com/neelrocketbots/helmr/commit/274d40dcfcb0f3a52f68ed906d0c16edddefaaeb))
* **ui:** isolated runners in the panel, gallery and screenshots ([9e5d470](https://github.com/neelrocketbots/helmr/commit/9e5d470f10f6c1e9f8aafc93e85bd0e9de5a07ce))
* **ui:** runner type and engine pages in setup ([824341f](https://github.com/neelrocketbots/helmr/commit/824341f9f0a8ca3a9f3dfbb704c87859b7f54ab4))
* **ui:** step bar, runner type cards and engine list ([88e6011](https://github.com/neelrocketbots/helmr/commit/88e6011ec8c9a1cde3a681b4ba157d9c0dbce531))
* wire isolated runners into the app ([1b06081](https://github.com/neelrocketbots/helmr/commit/1b06081065d71120d8e5108512492e6cfcb1307a))


### Bug Fixes

* ask GitHub again once an isolated runner's container connects ([9ad54b5](https://github.com/neelrocketbots/helmr/commit/9ad54b53c84d38d360c6e44e8330d2ca90ba9812))
* clean up exited containers of removed runners, and sweep images on Remove ([636c05d](https://github.com/neelrocketbots/helmr/commit/636c05ddaecf366d5d1a7cb13eab2dbcde203312))
* **core:** ask GitHub before Pause stops a waiting container ([277e4d7](https://github.com/neelrocketbots/helmr/commit/277e4d7d7f8d211dfdba896bc3b04d3a9465f865))
* **core:** bound waits for a stopped container's watcher ([73466da](https://github.com/neelrocketbots/helmr/commit/73466da0fece6f5ce907ae22eec931a5214187e7))
* **core:** clean up a cancelled isolated setup in its own task ([01a8331](https://github.com/neelrocketbots/helmr/commit/01a833133ad8fd5ed18ff3e3404e54171a581dec))
* **core:** confirm with inspect that a container ended ([9189eea](https://github.com/neelrocketbots/helmr/commit/9189eea30181dc75950566b4f36b569859fe5b70))
* **core:** delete runner images no runner or container uses ([2e941ef](https://github.com/neelrocketbots/helmr/commit/2e941efd7b6e399c44fb4817d2c984ca6878168a))
* **core:** hold a runner's prepared image so another runner never deletes it ([3955693](https://github.com/neelrocketbots/helmr/commit/3955693716bfaa4e9c304df2c14ac50e1d506fc0))
* **core:** isolated supervisor survives failed stops, keeps images until unused, rechecks GitHub before reconciling ([cf63e42](https://github.com/neelrocketbots/helmr/commit/cf63e42b81c9ba3afc4c66446fe1b4d4bce831a1))
* **core:** keep a stored runner this version cannot read ([8fe26f2](https://github.com/neelrocketbots/helmr/commit/8fe26f2cb79a33e44bac978d281f5e75c2a77067))
* **core:** let pause keep a container GitHub calls busy ([aa414dd](https://github.com/neelrocketbots/helmr/commit/aa414dddc9710ee7df743b0be70f0cf12f667326))
* **core:** never pull the runner image on docker run ([867dd91](https://github.com/neelrocketbots/helmr/commit/867dd9114397f36017c346c2a456b0208d6954e6))
* **core:** prepare again when the engine stops or loses the image ([29ff85e](https://github.com/neelrocketbots/helmr/commit/29ff85ee03ddc02cec8a3ac74b31a3b00df3254b))
* **core:** raise attention for an engine that keeps stopping ([c8f2137](https://github.com/neelrocketbots/helmr/commit/c8f2137c738d980dd9de5d336ce7b1fb8557c4b2))
* **core:** read a followed-again log by content, and calm re-follows ([568e14d](https://github.com/neelrocketbots/helmr/commit/568e14d82773befe19e7b47bd951efe61fb7763c))
* **core:** redact the JIT configuration when printed ([3c7fe77](https://github.com/neelrocketbots/helmr/commit/3c7fe77b28f024fcded675eb014dfaf115ee1b12))
* **core:** retry a 409 for a runner Helmr issued or GitHub dropped ([8b24fea](https://github.com/neelrocketbots/helmr/commit/8b24fea4946606bf3c301f7d8956ef45a008c14d))
* **core:** retry a failed isolated pause and keep a failed remove paused ([8dae8a5](https://github.com/neelrocketbots/helmr/commit/8dae8a50b49668e10e096e13108b309de36dc74b))
* **core:** runner image tag parsing, bundle lookup, build context names ([f934bef](https://github.com/neelrocketbots/helmr/commit/f934befe92c9ca8439bbbfb5daf0f708b6107eac))
* **core:** start Colima without making it the current Docker context ([057cd5a](https://github.com/neelrocketbots/helmr/commit/057cd5acc2ae77e3cf1ef1ce5ea571920f5aab72))
* **core:** tell a missing container from a failing engine ([a7d7497](https://github.com/neelrocketbots/helmr/commit/a7d74978a7a67d340726e03915f685ebfe8f033d))
* **core:** treat an Apple image delete as done when the image is gone ([fa75da3](https://github.com/neelrocketbots/helmr/commit/fa75da370cb56b18a1eb2c1c5adea96db041ab4f))
* count a runner that says Not yet as not running, and let go of an ended follow ([bb30737](https://github.com/neelrocketbots/helmr/commit/bb3073781b1f4a632b0c13488f9050e57b0d3fbd))
* deliver the runner's last lines before its container ends ([cf35e5c](https://github.com/neelrocketbots/helmr/commit/cf35e5ca5e2fbc4d379f15be53158f3b041319be))
* fit default isolated limits to the engine, and say when setup's cleanup did not finish ([eeb2b9f](https://github.com/neelrocketbots/helmr/commit/eeb2b9fdc20831f25653eb0789f7853da0cdc0fe))
* follow an adopted container again when its log follow ends while it runs ([a84e495](https://github.com/neelrocketbots/helmr/commit/a84e49592ed701a7c4102dbf74a96101bd56bef3))
* follow an Apple container through its console file ([6a2d237](https://github.com/neelrocketbots/helmr/commit/6a2d2375530baff038f032ec00ff62bbd95f147d))
* keep a runner setup left behind from being set up again on another engine ([198bf49](https://github.com/neelrocketbots/helmr/commit/198bf4907364fe86458ffbebd4f9e4396b61fe17))
* keep an image either the engine or the label names ([b02ffa3](https://github.com/neelrocketbots/helmr/commit/b02ffa3e169dee2de006004a9f3e0c4dc4def772))
* keep isolated runners under their own settings key ([8860cd7](https://github.com/neelrocketbots/helmr/commit/8860cd70a543e00fdfd80e7a160196fdfc0fbda2))
* name only where engine output was unreadable, never its text ([7e03a31](https://github.com/neelrocketbots/helmr/commit/7e03a31b2cf745ed7fe558d1a403ab67d3e40bd0))
* never stop a busy container when cleaning up a shadowed runner ([e5bdfd7](https://github.com/neelrocketbots/helmr/commit/e5bdfd76b0f9479f926d7b607c840d131f71b3b7))
* prefer a host runner over an isolated one for the same repository ([46a5a0a](https://github.com/neelrocketbots/helmr/commit/46a5a0a769147edebd10a1b670b9f52a7019a5c0))
* publish an image build's step within a second ([f8eb813](https://github.com/neelrocketbots/helmr/commit/f8eb813a059b386fdbc54932de64075ac68c4e4a))
* read an Apple container's log only when it has no console file ([fec64e6](https://github.com/neelrocketbots/helmr/commit/fec64e68e2f745197e11f8a084415f973219cf35))
* say the runner image is finishing once its build exports ([94750f7](https://github.com/neelrocketbots/helmr/commit/94750f7e2c0503ff0939801bab675e8aa064ac17))
* settle a bounded wait before cancelling its clock ([f2566c8](https://github.com/neelrocketbots/helmr/commit/f2566c88bbd917283b8f0390f6b1e40fbdc6b392))
* smoke checks only the app's own resources, failed setup undo keeps the runner stored ([1e1cd8b](https://github.com/neelrocketbots/helmr/commit/1e1cd8ba20241283dbadba0649827318947157a7))
* sweep images by what the engine says each container started from ([163515a](https://github.com/neelrocketbots/helmr/commit/163515afecbc325162dc8b567cb1b033c1a50fbc))
* **ui:** guard engine detection re-entry and Back, link every missing engine ([07c157a](https://github.com/neelrocketbots/helmr/commit/07c157a8ccbd92c138bc280c1780e20d2a0a9ece))
* **ui:** say which engines share a virtual machine, and when Helmr warns about forks ([c918e4f](https://github.com/neelrocketbots/helmr/commit/c918e4f5d7d1f9aa459d36379e44192a94ade480))
* **ui:** show a passing problem once, honest isolated history, hint only unavailable engines ([b245b8e](https://github.com/neelrocketbots/helmr/commit/b245b8e6e5cd8b45dd47770a4f78136bdce71cdb))
* wait quietly while GitHub holds a runner whose container stopped during a job ([1828121](https://github.com/neelrocketbots/helmr/commit/18281211fb3b8af0a34120ecaf660ccc8b20375e))

## [0.7.0](https://github.com/neelrocketbots/helmr/compare/v0.6.0...v0.7.0) (2026-12-05)


### Features

* draw the app icon in ocean blue ([a6c5718](https://github.com/neelrocketbots/helmr/commit/a6c571893d13fe07c6a02820fb0548d00965dc12))
* ocean blue accent and app icon ([54d722d](https://github.com/neelrocketbots/helmr/commit/54d722d5f8d75929b73c3c5aeaf2629b2ebf12a0))
* **site:** use ocean blue on the homepage ([9e4c4d3](https://github.com/neelrocketbots/helmr/commit/9e4c4d32cb0604eea273c9b1d42dccb7c63efd1d))
* use ocean blue as the accent colour ([60dec25](https://github.com/neelrocketbots/helmr/commit/60dec25ad70d68eb8b54926c37318e19a32fd2e1))


### Bug Fixes

* readable Cancel in the remove question, neutral notification on the site ([d968bf6](https://github.com/neelrocketbots/helmr/commit/d968bf63f564d0793058a44319d531c86ffc5616))
* **site:** centre the hero panel and round the screenshot corners ([96a70ca](https://github.com/neelrocketbots/helmr/commit/96a70cabbd982300a83a6c8f45c831a05485f530))
* **site:** centre the hero panel on the copy beside it ([98fd0d8](https://github.com/neelrocketbots/helmr/commit/98fd0d8d5a31ee5bb39e81bca3494b94e6e5d66a))
* **site:** keep the screenshots' rounded corners and the social image's layout ([a726e81](https://github.com/neelrocketbots/helmr/commit/a726e8150b0e3f3d8d4d3e12031591d234a976b1))
* **site:** round the screenshot corners again ([5696bdb](https://github.com/neelrocketbots/helmr/commit/5696bdbebb490d25d4d231e01994d6d60b5720f5))

## [0.6.0](https://github.com/neelrocketbots/helmr/compare/v0.5.0...v0.6.0) (2026-12-03)


### Features

* use the icon's ochre as the accent colour ([0890a7f](https://github.com/neelrocketbots/helmr/commit/0890a7f567a1d42a0329c4c9f9609f61994220b6))
* use the icon's ochre as the accent colour ([46135ba](https://github.com/neelrocketbots/helmr/commit/46135ba77d66e76c3f36237488b1a104974a24cd))


### Bug Fixes

* **site:** hang the hero panel under the menu bar wheel ([16701d9](https://github.com/neelrocketbots/helmr/commit/16701d9dca5f78bb32b5cfc292f5b0a2c607daf6))

## [0.5.0](https://github.com/neelrocketbots/helmr/compare/v0.4.0...v0.5.0) (2026-12-02)


### Features

* icons in place of words on the runner page ([a99761a](https://github.com/neelrocketbots/helmr/commit/a99761ab76a9e93f767f96912f4c00d7f5d776a7))
* name the running job once, with quieter links ([3e76367](https://github.com/neelrocketbots/helmr/commit/3e763675c0b2d2f699f50caeb6eda61837396c52))
* name the running job once; Settings in one pane ([c9809c5](https://github.com/neelrocketbots/helmr/commit/c9809c51d0c3d858f22efb3a482bd0272d999c77))
* Settings in one pane, without boxes in boxes ([0aefc7e](https://github.com/neelrocketbots/helmr/commit/0aefc7e97212539f80444c656d6df7e47c65404f))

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
