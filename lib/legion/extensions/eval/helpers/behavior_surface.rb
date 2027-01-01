# frozen_string_literal: true

module Legion
  module Extensions
    module Eval
      module Helpers
        module BehaviorSurface
          def skip_routes(**)
            %i[freeze_checks grade]
          end
        end
      end
    end
  end
end
