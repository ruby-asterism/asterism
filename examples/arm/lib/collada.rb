# COLLADA (.dae) to binary STL, for the meshes MuJoCo cannot read: every
# triangle of the visual scene with the transforms of the nodes above it, in
# metres and with z up. Reads what the maker's files have (matrix nodes, shared
# nodes, triangles) and refuses anything else rather than place it wrongly.
#
#   Collada.triangles(File.read("a.dae"))  # => [[[x, y, z], [x, y, z], [x, y, z]], ...]
#   Collada.to_stl(File.read("a.dae"))     # => String
#
# Needs rexml (a bundled gem of CRuby).
require "rexml/document"

module Collada
  class Error < StandardError; end

  IDENTITY = [[1.0, 0.0, 0.0, 0.0], [0.0, 1.0, 0.0, 0.0], [0.0, 0.0, 1.0, 0.0], [0.0, 0.0, 0.0, 1.0]].freeze
  # The file's up axis to z.
  UP = {
    "Z_UP" => IDENTITY,
    "Y_UP" => [[1.0, 0.0, 0.0, 0.0], [0.0, 0.0, -1.0, 0.0], [0.0, 1.0, 0.0, 0.0], [0.0, 0.0, 0.0, 1.0]].freeze,
    "X_UP" => [[0.0, -1.0, 0.0, 0.0], [0.0, 0.0, -1.0, 0.0], [1.0, 0.0, 0.0, 0.0], [0.0, 0.0, 0.0, 1.0]].freeze
  }.freeze
  TRANSFORMS = %w[rotate translate scale lookat skew].freeze
  OTHER_FACES = %w[polylist polygons trifans tristrips].freeze

  module_function

  def triangles(text)
    root = REXML::Document.new(text).root
    unit = child(root, "asset")&.then { |a| child(a, "unit") }&.attributes&.[]("meter")&.to_f || 1.0
    up = child(root, "asset")&.then { |a| child(a, "up_axis") }&.text&.strip || "Y_UP"
    base = UP.fetch(up) { raise Error, "up axis #{up}" }
    meshes = {}
    each_child(child(root, "library_geometries"), "geometry") { |g| meshes[g.attributes["id"]] = mesh(g) }
    shared = {}
    each_child(child(root, "library_nodes"), "node") { |n| shared[n.attributes["id"]] = n }
    found = []
    each_child(scene_of(root), "node") { |n| walk(n, base, meshes, shared, found) }
    raise Error, "no triangles in the scene" if found.empty?

    found.map { |t| t.map { |p| p.map { |v| v * unit } } }
  end

  def to_stl(text)
    list = triangles(text)
    out = ["from COLLADA by examples/arm/fetch.rb".ljust(80), list.size].pack("a80V")
    list.each { |a, b, c| out << [*normal(a, b, c), *a, *b, *c, 0].pack("e12v") }
    out
  end

  def child(parent, name) = parent&.children&.find { |e| e.is_a?(REXML::Element) && e.name == name }

  def each_child(parent, name, &) = parent&.children&.select { |e| e.is_a?(REXML::Element) && e.name == name }&.each(&)

  def scene_of(root)
    url = child(child(root, "scene"), "instance_visual_scene")&.attributes&.[]("url")
    scenes = child(root, "library_visual_scenes") or raise Error, "no visual scene"
    each_child(scenes, "visual_scene") { |s| return s if url.nil? || "##{s.attributes['id']}" == url }
    raise Error, "no scene #{url}"
  end

  # The triangles of one <geometry>, in its own coordinates.
  def mesh(geometry)
    m = child(geometry, "mesh") or return []
    other = OTHER_FACES.find { |n| child(m, n) }
    raise Error, "faces as <#{other}>" if other

    list = []
    each_child(m, "triangles") do |t|
      inputs = []
      each_child(t, "input") { |i| inputs << i }
      stride = inputs.map { |i| i.attributes["offset"].to_i }.max + 1
      vertex = inputs.find { |i| i.attributes["semantic"] == "VERTEX" } or raise Error, "triangles without VERTEX"
      points = positions(m, vertex.attributes["source"])
      offset = vertex.attributes["offset"].to_i
      index = child(t, "p").text.split.map(&:to_i).each_slice(stride).map { |s| s[offset] }
      raise Error, "triangle count" unless index.size == 3 * t.attributes["count"].to_i

      list.concat(index.each_slice(3).map { |abc| abc.map { |i| points.fetch(i) } })
    end
    list
  end

  def positions(mesh, vertices)
    v = nil
    each_child(mesh, "vertices") { |e| v = e if "##{e.attributes['id']}" == vertices }
    input = nil
    each_child(v, "input") { |i| input = i if i.attributes["semantic"] == "POSITION" }
    source = nil
    each_child(mesh, "source") { |s| source = s if "##{s.attributes['id']}" == input&.attributes&.[]("source") }
    raise Error, "no positions for #{vertices}" unless source

    accessor = child(child(source, "technique_common"), "accessor")
    raise Error, "positions with stride #{accessor.attributes['stride']}" unless accessor.attributes["stride"] == "3"

    child(source, "float_array").text.split.map(&:to_f).each_slice(3).to_a
  end

  def walk(node, above, meshes, shared, found)
    here = above
    node.children.each do |e|
      next unless e.is_a?(REXML::Element)
      raise Error, "a node with <#{e.name}>" if TRANSFORMS.include?(e.name)

      here = times(here, e.text.split.map(&:to_f).each_slice(4).to_a) if e.name == "matrix"
    end
    each_child(node, "instance_geometry") do |g|
      list = meshes.fetch(g.attributes["url"].delete_prefix("#")) { |id| raise Error, "no geometry #{id}" }
      found.concat(list.map { |t| t.map { |p| apply(here, p) } })
    end
    each_child(node, "instance_node") do |i|
      n = shared.fetch(i.attributes["url"].delete_prefix("#")) { |id| raise Error, "no node #{id}" }
      walk(n, here, meshes, shared, found)
    end
    each_child(node, "node") { |n| walk(n, here, meshes, shared, found) }
  end

  def times(a, b) = a.map { |row| (0..3).map { |j| (0..3).sum { |k| row[k] * b[k][j] } } }

  def apply(m, p) = m.first(3).map { |r| r[0] * p[0] + r[1] * p[1] + r[2] * p[2] + r[3] }

  def normal(a, b, c)
    u = b.zip(a).map { |x, y| x - y }
    v = c.zip(a).map { |x, y| x - y }
    n = [u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0]]
    len = Math.sqrt(n.sum { |x| x * x })
    len.zero? ? n : n.map { |x| x / len }
  end
end
