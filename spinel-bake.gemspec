# frozen_string_literal: true

require_relative "lib/spinel_bake/version"

Gem::Specification.new do |s|
  s.name = "spinel-bake"
  s.version = SpinelBake::VERSION
  s.summary = "Compute the constants marked `# spinel: bake` at build time for Spinel"
  s.description = "spinel-bake runs the files of the constants marked `# spinel: bake` at build time, " \
                  "under a guard that stops the reads of the build machine, and writes a copy of the " \
                  "source with their values, which an unchanged Spinel compiles."
  s.authors = ["Yudai Takada"]
  s.license = "MIT"
  s.homepage = "https://github.com/ydah/spinel-bake"
  s.metadata = {
    "source_code_uri" => s.homepage,
    "changelog_uri" => "#{s.homepage}/blob/master/CHANGELOG.md",
    "rubygems_mfa_required" => "true"
  }
  s.required_ruby_version = ">= 4.0"
  s.files = Dir["lib/**/*.{rb,c}", "exe/*", "docs/spec.md", "README.md", "CHANGELOG.md", "LICENSE"]
  s.bindir = "exe"
  s.executables = ["spinel-bake"]
end
