# Fetch the maker's myCobot 280 meshes (MODEL_PIN) into vendor/: one file at
# a time from the pinned commit, each checked against its sha256. Standard
# library only; nothing is installed outside this directory.
#
#   ruby examples/arm/fetch.rb
#
# The files are Elephant Robotics', under the Apache License 2.0 (their
# LICENSE comes along); they are not in this repository.
require "digest"
require "fileutils"
require "net/http"
require "uri"

DIR = __dir__

pin = File.readlines(File.join(DIR, "MODEL_PIN"), chomp: true)
          .reject { |l| l.start_with?("#") || l.strip.empty? }
          .to_h { |l| l.split(/:\s+/, 2) }
sums = pin.select { |k, _| k.start_with?("sha256.") }.transform_keys { |k| k.delete_prefix("sha256.") }
dest = File.join(DIR, "vendor", "mycobot_mujoco")

def get(url)
  res = Net::HTTP.get_response(URI(url))
  abort "fetch.rb: #{url}: #{res.code} #{res.message}" unless res.is_a?(Net::HTTPSuccess)
  res.body
end

sums.each do |path, want|
  to = File.join(dest, path)
  next if File.exist?(to) && Digest::SHA256.file(to).hexdigest == want

  puts "downloading #{path}"
  body = get("#{pin['raw']}/#{pin['commit']}/#{path}")
  got = Digest::SHA256.hexdigest(body)
  abort "fetch.rb: sha256 of #{path} is #{got}, pinned #{want}" unless got == want
  FileUtils.mkdir_p(File.dirname(to))
  File.binwrite(to, body)
end
puts "mycobot_mujoco #{pin['commit'][0, 7]}: #{sums.size} files, sha256 OK: #{dest}"
