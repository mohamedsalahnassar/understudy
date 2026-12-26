# Third-party software

Understudy is [MIT-licensed](../LICENSE). It uses the following. The archive of a release carries the full texts for what is compiled into the program.

| What | Licence | How it is used |
|---|---|---|
| [Yams](https://github.com/jpsim/Yams) (with LibYAML) | MIT | Compiled in |
| [swift-argument-parser](https://github.com/apple/swift-argument-parser) | Apache-2.0 with Runtime Library Exception | Compiled in |
| Gherkin keyword lists from [cucumber/gherkin](https://github.com/cucumber/gherkin), in `Sources/PlaybookKit/Dialects.generated.swift` | MIT, © Cucumber Ltd and contributors | Compiled in |
| [mlx-vlm](https://github.com/Blaizzy/mlx-vlm) and the other packages in `sidecar/requirements.txt` | see each package | Downloaded by `understudy setup --models`, only if you ask |
| [Qwen3-VL-2B-Instruct, 4-bit](https://huggingface.co/mlx-community/Qwen3-VL-2B-Instruct-4bit) and [MAI-UI-2B](https://huggingface.co/Tongyi-MAI/MAI-UI-2B) | Apache-2.0, as their model cards say | Passed on in our release `models-1`, with licence and notice; downloaded by the same command, only if you ask |
| [WebdriverIO native demo app](https://github.com/webdriverio/native-demo-app) and [appium-boilerplate](https://github.com/webdriverio/appium-boilerplate) | MIT | Downloaded by `scripts/fetch-subjects.sh` for the quickstart and the checks. `playbooks/wdio*` are rewritten from their tests. The app is seen in the pictures of this repository |

iOS, iPhone, Xcode and Android are trademarks of their owners. Understudy is not affiliated with Apple, Google, Anthropic or OpenAI.
