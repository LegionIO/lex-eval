# frozen_string_literal: true

require 'legion/extensions/eval/helpers/spec_runner'

module Legion
  module Extensions
    module Eval
      class Client
        include Runners::Evaluation
        include Runners::Annotation
        include Runners::AgenticReview
        include Runners::Online
        include Runners::CodeReview

        def initialize(db: nil, **opts)
          @db = db
          @opts = opts
          # Only the local constructor can opt in. Job arguments never grant execution.
          @local_spec_runner = Legion::Extensions::Eval::Helpers::SpecRunner.new if opts[:trusted_specs] == true
        end
      end
    end
  end
end
