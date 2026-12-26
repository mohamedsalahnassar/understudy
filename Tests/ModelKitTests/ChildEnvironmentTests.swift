import Testing
@testable import ModelKit

@Test func modelsReceiveOnlyRuntimeConfiguration() {
  let env = ["PATH": "/bin", ModelEnv.name("SECRET_USER"): "hidden", "HF_TOKEN": "hidden",
             "OPENAI_API_KEY": "hidden", "DATABASE_URL": "hidden", "OTHER_PASSWORD": "hidden"]
  #expect(ModelEnv.child(env) == ["PATH": "/bin"])
}
