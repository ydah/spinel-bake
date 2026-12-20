module DirGlob
  # spinel: bake
  T = Dir.glob(File.join(__dir__, "*")).size
end
