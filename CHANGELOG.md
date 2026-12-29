# Changelog

## [0.2.0](https://github.com/shrukan/wayfinder/compare/v0.1.0...v0.2.0) (2026-12-29)


### Features

* a calmer tree: counts in the footer, any entry in the right pane, open at once ([13a21dd](https://github.com/shrukan/wayfinder/commit/13a21dd947e1e72f407b1dc106dee84024450b3f))
* completion of packages, branches and tags, narrowed to what is typed ([b79230f](https://github.com/shrukan/wayfinder/commit/b79230f107ba8dbd894a7ea5df5af1b88fdf16be))
* flow for any language with a call hierarchy ([aba9681](https://github.com/shrukan/wayfinder/commit/aba9681236d0a7806170654a39e56f5ab9df4287))
* go is optional: peek, hover, refs and flow work without it ([eb42e7a](https://github.com/shrukan/wayfinder/commit/eb42e7aeb00f7cca9660081c8803ea8fae4b0d88))
* impact lists every changed file, and finds the tests of embedded files and testdata ([9ccdd16](https://github.com/shrukan/wayfinder/commit/9ccdd163557be9107fea6d72401931ebcb305d74))
* impact of a branch's changes ([03c9651](https://github.com/shrukan/wayfinder/commit/03c9651b44b0d9ffe66e663466a1803ecc9cc8f4))
* impact shows what changed in the code, and what matters most to test ([fb4c353](https://github.com/shrukan/wayfinder/commit/fb4c3532a8c997c9f90d7ff967d0d54a38c95751))
* peek and hover, from any language server ([f40134e](https://github.com/shrukan/wayfinder/commit/f40134e172be0572e1029f4c78510889dcaae9c5))
* references, with what wayfinder knows per language ([c4bc805](https://github.com/shrukan/wayfinder/commit/c4bc805a753ab472002ded018b2f5f6b6b6bafc5))
* run the tests a change reaches, from the impact view or a shell ([e88afad](https://github.com/shrukan/wayfinder/commit/e88afadf45a382ec88b2d9b34ce074562423c3a6))
* subcommands before flags, and a package's subpackages in one step ([15dee5c](https://github.com/shrukan/wayfinder/commit/15dee5c10b41374f2a15fdad89956afbf7a21ce0))


### Bug Fixes

* build the help index where no plugin manager did ([07b66e1](https://github.com/shrukan/wayfinder/commit/07b66e1327a6d5e178fa8c85c9b0b7ffb1afe7cc))
* impact finds the tests of methods that a template calls ([0ab474f](https://github.com/shrukan/wayfinder/commit/0ab474f24715c57fd4f9d98a0bbdf60c3bd9b1e0))
* impact reads file names with spaces and other letters, and says what untested leaves out ([6073deb](https://github.com/shrukan/wayfinder/commit/6073deb02b86340402b7f8133f6df3f761b660ce))
* problems of a module are one message, and too old a Go is said once ([79655be](https://github.com/shrukan/wayfinder/commit/79655bea46f9ab5dc423deba4757cb60f45ebaad))


### Documentation

* a README with pictures ([a11291e](https://github.com/shrukan/wayfinder/commit/a11291e3012d23e18a29cd95f5949829f957916f))
* a simpler README, with the badges explained ([43e3677](https://github.com/shrukan/wayfinder/commit/43e3677e13acf401446835bec1bbf853e8f3ae2e))
* the README describes the plugin by its features ([80d502c](https://github.com/shrukan/wayfinder/commit/80d502c47b2ae00d883a409c49117e87522ae290))

## 0.1.0 (2026-11-29)


### Features

* a footer with the entry under the cursor in full ([04ebb10](https://github.com/shrukan/wayfinder/commit/04ebb10ca63d731c5d96a0919e5d2ba043899ef8))
* configurable keys, described for which-key ([db65db5](https://github.com/shrukan/wayfinder/commit/db65db5fa30437f360f9a2dc61db643c105b0c4b))
* move between the float's panes on the keys that move between windows ([fee003b](https://github.com/shrukan/wayfinder/commit/fee003b50a953b83c1575057ba0516bf7600f899))
* version check, checkhealth, help, and what it needs to publish ([d97471b](https://github.com/shrukan/wayfinder/commit/d97471b6fbca2bb67f8a5bb587872bb947f07d9a))
* wayfinder, find your way around a Go codebase from Neovim ([63196c9](https://github.com/shrukan/wayfinder/commit/63196c91d1629d7e0f9564153e2d693414ef6475))
* which-key in the health check ([2846c33](https://github.com/shrukan/wayfinder/commit/2846c33233251784be0042d0e363da77f7ff387d))


### Bug Fixes

* find the function under the cursor without the Go grammar ([970a3cc](https://github.com/shrukan/wayfinder/commit/970a3cca5c14fe6ef6e332d06f3a0951e7677026))
* load at startup, so checkhealth and help are found ([8c7699e](https://github.com/shrukan/wayfinder/commit/8c7699ed080e7d726d208cae8d479878e2d3eac6))


### Documentation

* install with vim.pack, lazy.nvim or packages ([d566175](https://github.com/shrukan/wayfinder/commit/d5661751116ddc0ae384084cc402115d0942f3ff))
* which-key among the optional plugins ([22d2494](https://github.com/shrukan/wayfinder/commit/22d24944dd7b6b3b73e2b9a2ede0435bda5024ff))
