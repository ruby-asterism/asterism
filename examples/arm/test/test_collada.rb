# lib/collada.rb on a small file: units, the up axis, nested and shared nodes.
require "minitest/autorun"
require_relative "../lib/collada"

class TestCollada < Minitest::Test
  def dae(up: "Z_UP", inner: "<instance_geometry url='#g'/>")
    <<~XML
      <COLLADA xmlns="http://www.collada.org/2005/11/COLLADASchema" version="1.4.1">
        <asset><unit meter="0.001"/><up_axis>#{up}</up_axis></asset>
        <library_geometries><geometry id="g"><mesh>
          <source id="p"><float_array id="a" count="9">1 0 0 0 2 0 0 0 3</float_array>
            <technique_common><accessor source="#a" count="3" stride="3"/></technique_common></source>
          <vertices id="v"><input semantic="POSITION" source="#p"/></vertices>
          <triangles count="1"><input semantic="VERTEX" offset="0" source="#v"/><input semantic="NORMAL" offset="1" source="#n"/>
            <p>0 5 1 6 2 7</p></triangles>
        </mesh></geometry></library_geometries>
        <library_nodes><node id="part"><instance_geometry url="#g"/></node></library_nodes>
        <library_visual_scenes><visual_scene id="s">
          <node><matrix>0 -1 0 10  1 0 0 0  0 0 1 0  0 0 0 1</matrix>
            <node><matrix>1 0 0 5  0 1 0 0  0 0 1 0  0 0 0 1</matrix>#{inner}</node></node>
        </visual_scene></library_visual_scenes>
        <scene><instance_visual_scene url="#s"/></scene>
      </COLLADA>
    XML
  end

  def check(want, xml)
    want.zip(Collada.triangles(xml)[0]).each { |w, g| w.zip(g).each { |a, b| assert_in_delta a, b, 1e-12 } }
  end

  # The point 1 0 0: moved 5 along x by the inner node, turned and moved 10 by the outer.
  PLACED = [[0.010, 0.006, 0.0], [0.008, 0.005, 0.0], [0.010, 0.005, 0.003]].freeze

  def test_nodes_and_units
    check PLACED, dae
    check PLACED, dae(inner: "<instance_node url='#part'/>")
  end

  def test_up_axis
    check PLACED.map { |x, y, z| [x, -z, y] }, dae(up: "Y_UP")
  end

  def test_stl
    stl = Collada.to_stl(dae)
    assert_equal 84 + 50, stl.bytesize
    assert_equal 1, stl[80, 4].unpack1("V")
    assert_in_delta 0.006, stl[84 + 12 + 4, 4].unpack1("e"), 1e-7
  end

  def test_refuses_what_it_does_not_place
    assert_raises(Collada::Error) { Collada.triangles(dae(inner: "<rotate>0 0 1 90</rotate><instance_geometry url='#g'/>")) }
  end
end
