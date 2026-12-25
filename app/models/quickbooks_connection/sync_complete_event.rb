class QuickbooksConnection::SyncCompleteEvent
  attr_reader :connection

  def initialize(connection)
    @connection = connection
  end

  def broadcast
    connection.broadcast_refresh
  end
end
