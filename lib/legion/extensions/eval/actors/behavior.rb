# frozen_string_literal: true

require 'legion/extensions/actors/subscription'

module Legion
  module Extensions
    module Eval
      module Actor
        class Behavior < Legion::Extensions::Actors::Subscription
          use_runner true
          generate_task false
          check_subtask true
          manual_ack true
          prefetch 1
        end
      end
    end
  end
end
