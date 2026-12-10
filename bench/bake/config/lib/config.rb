module Config
  def self.parse(path)
    conf = {}
    sec = {}
    File.readlines(path, chomp: true).each do |line|
      next if line.empty? || line.start_with?("#")
      if line.start_with?("[")
        sec = {}
        conf[line[1..-2]] = sec
      else
        k, v = line.split("=", 2)
        sec[k.strip] = v.strip
      end
    end
    conf
  end

  # spinel: bake
  CONF = parse(File.join(__dir__, "../data/app.conf")).freeze
end
