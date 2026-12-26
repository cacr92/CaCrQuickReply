# Validate both package versions and target links before generating the UI test project.
require "json"
require "open3"
require "tmpdir"
require "yaml"

manifest = Dir.mktmpdir do |dir|
  output, status = Open3.capture2("swift", "package", "--scratch-path", dir, "dump-package")
  abort "无法读取 Package.swift" unless status.success?
  JSON.parse(output)
end
pins = JSON.parse(File.read("Package.resolved")).fetch("pins")
  .to_h { |pin| [pin.fetch("identity"), pin.fetch("state").fetch("version")] }
project = YAML.safe_load(File.read("UITests/project.yml"))
packages = project.fetch("packages").to_h do |name, spec|
  identity = File.basename(spec.fetch("url")).sub(/\.git\z/, "").downcase
  version = pins.fetch(identity)
  abort "#{name} 应锁定为 #{version}" unless spec["exactVersion"] == version
  [name, identity]
end
direct = manifest.fetch("dependencies").map { |dep| dep.fetch("sourceControl").first.fetch("identity") }
unless direct.sort == packages.values.sort
  abort "UI 测试直接依赖缺少 #{direct - packages.values}，多出 #{packages.values - direct}"
end

targets = manifest.fetch("targets").to_h { |target| [target.fetch("name"), target] }
{ "QuickReplyCore" => "QuickReplyCore", "QuickReply" => "QuickReplyUITestApp" }.each do |name, ui|
  expected = targets.fetch(name).fetch("dependencies").map do |dep|
    product, package = dep["product"] || dep.fetch("byName")
    next if package.nil? && targets.key?(product)
    [(package || product).downcase, product]
  end.compact
  actual = project.fetch("targets").fetch(ui).fetch("dependencies").map do |dep|
    next unless dep.key?("package")
    [packages.fetch(dep.fetch("package")), dep.fetch("product")]
  end.compact
  abort "#{ui} 的依赖未对齐，期望 #{expected}，实际 #{actual}" unless expected.sort == actual.sort
end
