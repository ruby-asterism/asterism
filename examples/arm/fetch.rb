# Fetch the maker's myCobot 280 and gripper meshes (MODEL_PIN) into vendor/:
# one file at a time from the pinned commits, each checked against its sha256.
# The gripper's are COLLADA files, which MuJoCo does not read, so they are
# turned into STL here; RViz (ros2/) takes the .dae files as they are. Only
# what comes with CRuby; nothing is installed outside this directory.
#
#   ruby examples/arm/fetch.rb
#
# The files are Elephant Robotics', under the Apache License 2.0 (the arm)
# and BSD licenses (the gripper); their LICENSE files come along. Neither
# they nor the converted ones are in this repository.
require "digest"
require "fileutils"
require "net/http"
require "uri"
require_relative "lib/collada"

DIR = __dir__

pins = File.readlines(File.join(DIR, "MODEL_PIN"), chomp: true)
           .reject { |l| l.start_with?("#") || l.strip.empty? }
           .map { |l| l.split(/:\s+/, 2) }
           .slice_before { |k, _| k == "name" }
           .map(&:to_h)

def get(url)
  res = Net::HTTP.get_response(URI(url))
  abort "fetch.rb: #{url}: #{res.code} #{res.message}" unless res.is_a?(Net::HTTPSuccess)
  res.body
end

pins.each do |pin|
  dest = File.join(DIR, "vendor", pin.fetch("name"))
  sums = pin.select { |k, _| k.start_with?("sha256.") }.transform_keys { |k| k.delete_prefix("sha256.") }
  sums.each do |path, want|
    to = File.join(dest, path)
    unless File.exist?(to) && Digest::SHA256.file(to).hexdigest == want
      puts "downloading #{path}"
      body = get("#{pin['raw']}/#{pin['commit']}/#{path}")
      got = Digest::SHA256.hexdigest(body)
      abort "fetch.rb: sha256 of #{path} is #{got}, pinned #{want}" unless got == want
      FileUtils.mkdir_p(File.dirname(to))
      File.binwrite(to, body)
    end
    # The arm's own .dae files are RViz's; MuJoCo has them as STL already.
    next unless File.basename(path).match?(/\Agripper_.*\.dae\z/)

    FileUtils.mkdir_p(File.join(dest, "stl"))
    File.binwrite(File.join(dest, "stl", "#{File.basename(path, '.dae')}.stl"), Collada.to_stl(File.read(to)))
  end
  puts "#{pin['name']} #{pin['commit'][0, 7]}: #{sums.size} files, sha256 OK: #{dest}"
end
