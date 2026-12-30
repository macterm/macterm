# settings.rb <file> [<section.key> <default>]: a value of Macterm's
# settings.yaml, for record-demos.sh. With no key, it only checks the file.
# A file that is not there gives each default. A key that is not in the file
# gives its default.
#
# It exits 2 for a file that the app would refuse: YAML that does not parse,
# or a mapping with a key two times. The app's parser refuses a duplicate key
# and keeps its last good values, and Ruby's would take the last one, so a
# check could pass for a value that the app does not use.
#
# /usr/bin/ruby, because the python3 of macOS has no YAML parser.
require "yaml"

def duplicate(node, where)
  case node
  when Psych::Nodes::Mapping
    keys = node.children.each_slice(2).map { |key, _| key.respond_to?(:value) ? key.value : key.to_ruby.to_s }
    twice = keys.find { |key| keys.count(key) > 1 }
    return "#{where}#{twice} is in the file two times: keep one" if twice
    node.children.each_slice(2) do |key, value|
      found = duplicate(value, "#{where}#{key.respond_to?(:value) ? key.value : ""}.")
      return found if found
    end
  when Psych::Nodes::Sequence, Psych::Nodes::Document, Psych::Nodes::Stream
    node.children.each do |child|
      found = duplicate(child, where)
      return found if found
    end
  end
  nil
end

file, path, fallback = ARGV
data = nil
if File.exist?(file)
  begin
    # The app reads a file with a byte order mark.
    stream = Psych.parse_stream(File.read(file, mode: "r:bom|utf-8"))
  rescue Psych::SyntaxError => e
    warn e.message
    exit 2
  end
  problem = duplicate(stream, "")
  if problem
    warn problem
    exit 2
  end
  document = stream.children.first
  data = document && document.to_ruby
end
exit 0 if path.nil?

section, key = path.split(".", 2)
value = data.is_a?(Hash) && data[section].is_a?(Hash) ? data[section][key] : nil
puts value.nil? ? fallback : value
