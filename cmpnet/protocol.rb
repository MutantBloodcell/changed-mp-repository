require 'json'

module CMPNet
  PROTOCOL_VERSION = 1

  module Opcode
    HANDSHAKE    = 0x01
    PING         = 0x02
    PONG         = 0x03
    SERVER_LIST  = 0x10
    JOIN_SERVER  = 0x11
    LEAVE_SERVER = 0x12
    MAP_CHANGE   = 0x20
    PLAYER_MOVE  = 0x21
    PLAYER_LEAVE = 0x22
    SWITCH_SYNC  = 0x23
    CHAT_MSG     = 0x30
    SYSTEM_MSG   = 0x31
    ADMIN_CMD    = 0x40
    KICKED       = 0x41
    BANNED       = 0x42
    MOD_EVENT    = 0x50
    FE_STATE     = 0x51
    ERROR        = 0xFF
  end

  def self.encode(op, pay = {})
    b = pay.to_json
           .encode('UTF-8')
    [op, b.bytesize].pack('Cn') +
      b
  end

  def self.decode(bytes)
    d = bytes.is_a?(Array) ?
      bytes.pack('C*') : bytes.b
    return nil if d.bytesize < 3

    op, len = d.unpack('Cn')
    return nil if
      d.bytesize < 3 + len

    raw = d.byteslice(3, len)
           .force_encoding('UTF-8')
    pay = raw.empty? ? {} :
      JSON.parse(
        raw,
        symbolize_names: true
      )
    [op, pay]
  rescue JSON::ParserError
    nil
  end
end
